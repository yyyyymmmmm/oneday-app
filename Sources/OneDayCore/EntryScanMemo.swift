import Foundation

/// 助手气泡派生扫描的打包产出：引用标注剥离后，
/// 卡片围栏拆分（cards + 剥后正文）、云电脑目标、
/// 裸路径内联图候选、独立成行路径集。旧标记族
/// （[[card:]]/[[deliver:]]/[[vreq:]]/MEDIA:）已删，
/// 旧历史中的标记原文按纯文本降级显示。
public struct AssistantTextScans: Equatable, Sendable {
    /// 正文：引用标注与合法卡片围栏摘除后
    public let text: String
    public let cards: [CardFence]
    /// nil 表示普通消息。结构化文件消息的正文和文件必须在同一遍解析。
    public let envelopeFiles: [FilePart]?
    public let cloudComputer: CloudComputerMarkerSplit
    public let inlineCandidates: [FileRefDetector.InlineImageRef]
    /// detectStandaloneAnchored 的路径集（出现序去重）
    public let standalonePaths: [String]

    /// Registered-delivery ids carried by file fences.
    public var deliveryIDs: [String] {
        cards.compactMap(\.deliveryID)
    }

    public init(
        text: String,
        cards: [CardFence],
        cloudComputer: CloudComputerMarkerSplit = CloudComputerMarkerSplit(text: "", targets: []),
        inlineCandidates: [FileRefDetector.InlineImageRef],
        standalonePaths: [String],
        envelopeFiles: [FilePart]? = nil
    ) {
        self.text = text
        self.cards = cards
        self.cloudComputer = cloudComputer
        self.inlineCandidates = inlineCandidates
        self.standalonePaths = standalonePaths
        self.envelopeFiles = envelopeFiles
    }
}

/// §199（2026-11-13）条目级派生扫描记忆盒
///
/// 出处与定因：一层审计（chat-page-bigfactory-
/// audit-20261113.md §2.2）——助手气泡每遍 body 对
/// 正文裸奔多组全文扫描，无任何按条目缓存；滚动逐帧
/// 全页重跑时按帧计费，是滑动卡的主体成本。对照
/// 组 MarkdownParser／InlineRunBuilder 早有 Core 级
/// 备忘（§167），唯独这组派生扫描裸奔，本盒补齐。
///
/// 纪律：
/// - 键＝条目 id × 内容哈希（FNV-1a 64 位＋字节数
///   双因子），内容不变恒命中、内容一变（流式增
///   长/编辑）自动失效，不设显式失效路；
/// - 五组扫描全是纯函数（同入参恒同出参），记忆
///   化不改变任何输出；stripping 的入参除正文外
///   还有「摘行集」——它由 App 层存在性判定派生
///   （会随后到元数据翻转），故摘行结果单独一盒、
///   键里并入摘行集签名，存在性一变即重算，语义
///   与旧逐遍现算恒等；
/// - plainText（长按菜单文本口径）同属每遍现算的
///   全文派生（施工图包 1 ②并列），同盒治理；
/// - 计数（命中/未命中）即验收代理指标，与
///   MarkdownParseMetrics 同口径：同内容第二遍起
///   未命中不增长（EntryScanMemoTests 断言）。
public enum EntryScanMemo {
    private static let scansBox =
        ParseMemoBox<AssistantTextScans>(capacity: 256)
    private static let strippedBox =
        ParseMemoBox<String>(capacity: 256)
    private static let plainBox =
        ParseMemoBox<String>(capacity: 256)
    private static let facetBox =
        ParseMemoBox<[String]>(capacity: 256)

    /// 派生扫描打包（摘行一组入参含 App 层存在性
    /// 派生量，走 displayText 单独一盒）
    public static func scans(
        entryID: UUID,
        content: String,
        remoteImagePaths: [String]
    ) -> AssistantTextScans {
        let key = "scan|\(entryID.uuidString)"
            + "|\(content.count)|\(contentHash(content))"
            + "|\(contentHash(remoteImagePaths.joined(separator: "\u{1}")))"
        return scansBox.value(for: key) {
            if content.first(where: { !$0.isWhitespace }) == "{",
               let blocks = MessageBlockCodec.decodeEnvelope(content),
               blocks.contains(where: { if case .file = $0 { return true }; return false }) {
                var seen = Set<String>()
                var text: [String] = []
                var files: [FilePart] = []
                for block in blocks {
                    switch block {
                    case .text(let value): text.append(value)
                    case .file(let part) where part.isValid:
                        if seen.insert(part.fileID).inserted { files.append(part) }
                    default: break
                    }
                }
                let body = text.joined(separator: "\n\n")
                return AssistantTextScans(
                    text: files.isEmpty && body.isEmpty ? "文件暂时无法显示" : body,
                    cards: [], inlineCandidates: [], standalonePaths: [], envelopeFiles: files)
            }
            // 链首预处理：引用标注先剥，下游扫描与
            // 全部呈现只见剥后正文
            let citation = CitationMarker.strip(in: content)
            let fence = CardFence.extract(from: citation)
            let cloudComputer = CloudComputerMarker.split(in: fence.strippedText)
            let inline = FileRefDetector.inlineImageCandidates(
                in: cloudComputer.text,
                excluding: remoteImagePaths
            )
            var seen = Set<String>()
            var standalone: [String] = []
            for ref in FileRefDetector.detectStandaloneAnchored(
                in: cloudComputer.text
            ) where seen.insert(ref.path).inserted {
                standalone.append(ref.path)
            }
            return AssistantTextScans(
                text: cloudComputer.text,
                cards: fence.cards,
                cloudComputer: cloudComputer,
                inlineCandidates: inline,
                standalonePaths: standalone
            )
        }
    }

    /// 摘行：正文＝围栏拆分后的文本，摘行集由
    /// 消费方按存在性确证派生——签名
    /// 入键，集合一变即失效重算
    public static func displayText(
        entryID: UUID,
        mediaText: String,
        stripPaths: Set<String>
    ) -> String {
        let signature = contentHash(
            stripPaths.sorted().joined(separator: "\u{1}")
        )
        let key = "strip|\(entryID.uuidString)"
            + "|\(mediaText.count)|\(contentHash(mediaText))"
            + "|\(signature)"
        return strippedBox.value(for: key) {
            FileRefDetector.strippingStandaloneLines(
                in: mediaText, paths: stripPaths
            )
        }
    }

    /// 长按菜单的纯文本口径（助手消息剥 Markdown）
    public static func plainText(
        entryID: UUID, content: String
    ) -> String {
        let key = "plain|\(entryID.uuidString)"
            + "|\(content.count)|\(contentHash(content))"
        return plainBox.value(for: key) {
            MessagePlainText.make(from: content)
        }
    }

    /// facet 路径集（§333，待办 143 根治）：整行
    /// 备忘键的 facet 摘要（App 层 ChatNativeRow-
    /// Height.entryFacetDigest）需要的助手行文件
    /// 路径全集——行内候选＋独立成行＋
    /// 整条消息路径＋组合排除口径锚定探测五源并
    /// 集。此前消费方在每趟行键组装时对正文现算
    /// 后两源（wholeMessagePath 与组合排除口径的
    /// detectStandaloneAnchored 不在 scans 的备
    /// 忘口径内），长会话每趟 body 求值全表重扫，
    /// 是量测台（§331）落成后滚动热路径上残余的
    /// 主线程同步全扫。本盒把并集本身收进条目级
    /// 备忘：键与 scans 同式（条目 id×内容哈希×
    /// 远端图集哈希），内容不变恒命中、第二趟起
    /// 零重扫；产出与逐遍现算逐字相等（EntryScan-
    /// MemoTests 对拍钉住）
    public static func facetPaths(
        entryID: UUID,
        content: String,
        remoteImagePaths: [String]
    ) -> [String] {
        let key = "facet|\(entryID.uuidString)"
            + "|\(content.count)|\(contentHash(content))"
            + "|\(contentHash(remoteImagePaths.joined(separator: "\u{1}")))"
        return facetBox.value(for: key) {
            let scans = scans(
                entryID: entryID, content: content,
                remoteImagePaths: remoteImagePaths
            )
            var paths = Set<String>()
            paths.formUnion(
                scans.inlineCandidates.map(\.path)
            )
            paths.formUnion(scans.standalonePaths)
            let wholePathRef = FileRefDetector
                .wholeMessagePath(in: scans.text)
            if let wholePathRef {
                paths.insert(wholePathRef.path)
            }
            let fileRefs = FileRefDetector
                .detectStandaloneAnchored(
                    in: content,
                    excluding: remoteImagePaths
                        + scans.inlineCandidates
                            .map(\.path)
                        + (wholePathRef.map { [$0.path] }
                            ?? [])
                )
            paths.formUnion(fileRefs.map(\.path))
            return paths.sorted()
        }
    }

    // MARK: - 验收读面（与 MarkdownParseMetrics 同口径）

    public struct Metrics: Equatable {
        public var scanHits: Int
        public var scanMisses: Int
        public var stripHits: Int
        public var stripMisses: Int
        public var plainHits: Int
        public var plainMisses: Int
        public var facetHits: Int
        public var facetMisses: Int
    }

    public static func metrics() -> Metrics {
        let scans = scansBox.metrics()
        let strip = strippedBox.metrics()
        let plain = plainBox.metrics()
        let facet = facetBox.metrics()
        return Metrics(
            scanHits: scans.hits, scanMisses: scans.misses,
            stripHits: strip.hits, stripMisses: strip.misses,
            plainHits: plain.hits, plainMisses: plain.misses,
            facetHits: facet.hits, facetMisses: facet.misses
        )
    }

    public static func resetMetrics() {
        scansBox.resetMetrics()
        strippedBox.resetMetrics()
        plainBox.resetMetrics()
        facetBox.resetMetrics()
    }

    public static func removeAll() {
        scansBox.removeAll()
        strippedBox.removeAll()
        plainBox.removeAll()
        facetBox.removeAll()
    }

    /// FNV-1a 64 位（确定性、无随机种子）：只作缓
    /// 存键因子——与条目 id、字节数三重合围，碰撞
    /// 需同条目同长度同哈希三重巧合，不作任何安
    /// 全/正确性判定用途
    private static func contentHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }
}
