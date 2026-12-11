import XCTest
@testable import OneDayCore

/// 引用标注剥离钉测（2026-12-02，用户真机截图
/// 报障）：带搜索的中转模型以 Unicode 私有区字
/// 符定界的引用标注（E200 起、E202 分隔、E201
/// 止）原样上屏成方框乱码。本组逐项钉死剥离口
/// 径防漂移：完整跨度整段删、落单残字清、流式
/// 未闭合暂扣、代码围栏不剥、正常文本零误伤。
/// 落定路经 EntryScanMemo 扫描链首、直播路经
/// 发布单点，两路同函数——接线在本组末尾钉。
final class CitationMarkerTests: XCTestCase {

    private let span1 = "\u{E200}cite\u{E202}turn2search0\u{E201}"
    private let span2 = "\u{E200}cite\u{E202}turn2search0\u{E202}turn2search4\u{E201}"

    // MARK: - 完整跨度

    /// 截图原形：句末紧贴的单引用跨度整段消失，
    /// 前后正文逐字不动
    func testSingleSpanInline() {
        let text = "你的车是普通燃油车。\(span1)按现行规则："
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "你的车是普通燃油车。按现行规则："
        )
    }

    /// 多引用跨度（截图第二处原形）：E202 分隔
    /// 的两个引用名随跨度一并删除
    func testMultiReferenceSpan() {
        let text = "是否受影响还取决于你是否进入限行区域；"
            + "新能源专用号牌车辆不受该规则限制。\(span2)\n\n"
            + "你刚才提供的时间是 2026 年 12 月 2 日。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "是否受影响还取决于你是否进入限行区域；"
                + "新能源专用号牌车辆不受该规则限制。\n\n"
                + "你刚才提供的时间是 2026 年 12 月 2 日。"
        )
    }

    /// 跨度在标点之前：删后标点紧贴正文，不留
    /// 空格不留残字
    func testSpanBeforePunctuation() {
        let text = "周二限行 2 和 7\(span1)。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "周二限行 2 和 7。"
        )
    }

    /// 整条消息只有一跨：剥成空串（气泡不渲染
    /// 由上层按空文判）
    func testSpanOnlyMessage() {
        XCTAssertEqual(CitationMarker.strip(in: span1), "")
    }

    // MARK: - 残留收拾

    /// 跨度两侧各有空格：删除后双空格压单空格
    func testDoubleSpaceCollapsedAfterRemoval() {
        let text = "结论 \(span1) 如上。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "结论 如上。"
        )
    }

    /// 跨度前空格、后接中文标点：标点前的残留
    /// 空格摘除（「规则 ，」不是中文排版）
    func testSpaceBeforeCjkPunctuationRemoved() {
        let text = "规则 \(span1)，继续说明。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "规则，继续说明。"
        )
    }

    /// 纯标注行：整行摘除、段落直接相邻，不留
    /// 空行增生
    func testSpanOnlyLineDropped() {
        let text = "段一。\n\(span1)\n段二。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "段一。\n段二。"
        )
    }

    /// 标注行夹在空行之间：摘后仍只一个空行
    /// （collapseBlankRuns 同法）
    func testBlankRunsCollapsed() {
        let text = "段一。\n\n\(span1)\n\n段二。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "段一。\n\n段二。"
        )
    }

    // MARK: - 流式未闭合

    /// 直播中途：E201 还没到——从 E200 起整段
    /// 暂扣不上屏，已到正文原样
    func testUnclosedSpanHeldBack() {
        let partial = "正在说明\u{E200}cite\u{E202}turn2se"
        XCTAssertEqual(
            CitationMarker.strip(in: partial),
            "正在说明"
        )
    }

    /// 闭合到达后：同一文本整段剥离，与暂扣态
    /// 衔接无残留
    func testUnclosedThenClosedStripsFully() {
        let full = "正在说明\(span1)完毕。"
        XCTAssertEqual(
            CitationMarker.strip(in: full),
            "正在说明完毕。"
        )
    }

    /// 终局仍未闭合（模型断流/服务端原文就残）：
    /// 整段丢弃，不把 cite 字样漏给用户
    func testUnclosedAtEndDropped() {
        let text = "前文。\u{E200}cite\u{E202}turn2search0"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "前文。"
        )
    }

    /// 未闭合跨度跨行：E201 出现前的内容全在
    /// 跨度内（含换行后的行），按跨度口径丢弃
    func testUnclosedSpanCrossesLines() {
        let text = "甲\u{E200}cite\n乙"
        XCTAssertEqual(CitationMarker.strip(in: text), "甲")
    }

    // MARK: - 落单残字

    /// 落单的 E202/E201（无 E200 起头）：只清
    /// 残字本身，两侧正文不动
    func testStrayMarkersRemoved() {
        XCTAssertEqual(
            CitationMarker.strip(in: "甲\u{E202}乙"),
            "甲乙"
        )
        XCTAssertEqual(
            CitationMarker.strip(in: "甲\u{E201}乙"),
            "甲乙"
        )
    }

    // MARK: - 不误伤

    /// 正常文本零误伤：中文方括号、普通英文
    /// cite 单词、与引用名同形的纯文本都在，无
    /// 私有区字符即逐字返回
    func testNormalTextUntouched() {
        let text = "【提示】引用请 cite 来源，"
            + "例如 turn2search0 不是标注。\n第二行照旧。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    /// 未被剥行上的既有双空格不许顺手改动：
    /// 收拾只作用于被剥过的行
    func testUntouchedLineKeepsDoubleSpace() {
        let text = "第一行  有双空格。\n第二行。\(span1)"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "第一行  有双空格。\n第二行。"
        )
    }

    /// 幂等：剥过的文本再剥逐字不变
    func testIdempotent() {
        let text = "甲。\(span2)\n\n乙 \(span1) 丙。"
        let once = CitationMarker.strip(in: text)
        XCTAssertEqual(CitationMarker.strip(in: once), once)
    }

    // MARK: - 代码围栏口径

    /// 围栏内的同形字节是原文呈现：整段保留，
    /// 围栏外的跨度照剥
    func testFencedBlockPreserved() {
        let text = "示例：\n```\n\(span1)\n```\n正文。\(span1)"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "示例：\n```\n\(span1)\n```\n正文。"
        )
    }

    /// 标注只出现在围栏内：全文逐字返回（呈现
    /// 层不许碰代码原文分毫）
    func testMarkersOnlyInsideFenceVerbatim() {
        let text = "代码：\n```swift\nlet s = \"\(span1)\"\n```"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    // MARK: - 接线（落定扫描链）

    /// 落定路接线钉：EntryScanMemo 扫描链产出
    /// 的呈现正文已剥（链首预处理在席），且无
    /// 标注的旧内容链产出与逐遍现算逐字相等
    func testScansChainStripsCitations() {
        let content = "结论如下。\(span2)\n后文照旧。"
        let scans = EntryScanMemo.scans(
            entryID: UUID(), content: content,
            remoteImagePaths: []
        )
        XCTAssertEqual(
            scans.text,
            "结论如下。\n后文照旧。"
        )
        XCTAssertFalse(
            scans.text.unicodeScalars.contains {
                $0.value >= 0xE200 && $0.value <= 0xE202
            }
        )
    }

    // MARK: - 横扫扩族（2026-12-02 同日横扫）

    /// 私有区其余码点（实样 0、防御处理）：落单
    /// 的 E001/F8FF/补充面 F0000 都是无字形残
    /// 字，只清残字本身、两侧正文不动
    func testStrayPrivateUseCharsRemoved() {
        XCTAssertEqual(
            CitationMarker.strip(in: "甲\u{E001}乙"),
            "甲乙"
        )
        XCTAssertEqual(
            CitationMarker.strip(in: "甲\u{F8FF}乙"),
            "甲乙"
        )
        XCTAssertEqual(
            CitationMarker.strip(
                in: "甲\u{10FFFD}乙"
            ),
            "甲乙"
        )
    }

    /// 纯残字行：整行摘除（与纯标注行同口径）
    func testStrayPrivateUseOnlyLineDropped() {
        let text = "段一。\n\u{E005}\n段二。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "段一。\n段二。"
        )
    }

    /// 跨度内混有其他私有区码点：随跨度一并消
    /// 失，不留残字
    func testSpanWithOtherPrivateUseInside() {
        let text = "结论。\u{E200}cite\u{E001}"
            + "\u{E202}turn2search0\u{E201}完毕。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "结论。完毕。"
        )
    }

    /// 围栏内的私有区残字是原文呈现：保留；
    /// 围栏外照清
    func testPrivateUseInsideFencePreserved() {
        let text = "示例：\n```\n\u{E001}\n```\n正文\u{E001}。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "示例：\n```\n\u{E001}\n```\n正文。"
        )
    }

    // MARK: - 括号形引用（防御处理）

    /// 括号形引用（ChatGPT 系导出形）：括号内
    /// 含完整 turn 令牌＋† 行号，整段剥离
    func testLenticularCitationStripped() {
        let text = "正文。【turn2search0†L1-L3】下文。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "正文。下文。"
        )
    }

    /// 同行两处括号形引用：逐一剥离
    func testLenticularTwoSpansOneLine() {
        let text = "甲【turn0news1】乙【turn3open2】丙。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "甲乙丙。"
        )
    }

    /// 纯括号形引用行：整行摘除
    func testLenticularOnlyLineDropped() {
        let text = "段一。\n【turn2search0】\n段二。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "段一。\n段二。"
        )
    }

    /// 括号形在标点之前：删后标点紧贴正文
    func testLenticularBeforePunctuation() {
        let text = "周二限行 2 和 7【turn2search1】。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "周二限行 2 和 7。"
        )
    }

    /// 流式半截（令牌已完整、】未到）：自【起
    /// 暂扣不上屏
    func testLenticularUnclosedConfirmedHeld() {
        XCTAssertEqual(
            CitationMarker.strip(in: "正文【turn2search0"),
            "正文"
        )
    }

    /// 流式半截（令牌尚是前缀、已到文末）：同
    /// 样暂扣——纯函数逐快照重算，形态坐实后
    /// 走整段剥离、破灭后自动释放
    func testLenticularPartialTokenTailHeld() {
        XCTAssertEqual(
            CitationMarker.strip(in: "正文【turn2se"),
            "正文"
        )
        XCTAssertEqual(
            CitationMarker.strip(in: "正文【tur"),
            "正文"
        )
    }

    /// 未闭合括号形跨行：】出现前的内容全在跨
    /// 度内，】后正文恢复
    func testLenticularUnclosedCrossesLines() {
        let text = "正文【turn2search0†L1\n续行】后文。"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "正文\n后文。"
        )
    }

    /// 终局未闭合（令牌完整、】永不到）：整段
    /// 丢弃，与私有区跨度同口径
    func testLenticularUnclosedAtEndDropped() {
        let text = "前文。【turn2search0†L1"
        XCTAssertEqual(
            CitationMarker.strip(in: text),
            "前文。"
        )
    }

    // MARK: - 括号形零误伤

    /// 正当中文括号：括号内无 turn 令牌，逐字
    /// 不动（用户消息里 【】 的正当用法实证在
    /// 库，清洗锚只认令牌）
    func testLegitLenticularBracketKept() {
        let text = "【提示】引用请 cite 来源。\n【注意】另一行。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    /// 括号外裸令牌＋正当括号并存：裸令牌是正
    /// 当正文（讨论引用名本身），整段逐字不动
    /// ——裸剥禁区钉死
    func testBareTokenBesideLegitBracketKept() {
        let text = "【提示】例如 turn2search0 不是标注。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    /// 半截令牌后跟正文（形态已破灭）：不是引
    /// 用前缀，括号与内文逐字保留
    func testBrokenPrefixBracketKept() {
        let text = "说明【turn2se 指南】照旧。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    /// 英文教程词起头的括号：turn 前缀后混入
    /// 其他字符即非引用形，逐字保留
    func testTutorialBracketKept() {
        let text = "参考【tutorial 教程】一文。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    // MARK: - 不处理族的零误伤钉（裁定留痕）

    /// XML/HTML 讨论形（裁定不处理，实样 0）：
    /// 正文讨论标签与实体是正当内容——命令示
    /// 例里的尖括号令牌在 state.db 有实证，剥
    /// 标签必误伤，故整段逐字不动
    func testMarkupDiscussionUntouched() {
        let text = "示例：<thinking> 与 <br>、&nbsp; "
            + "都是要讨论的标签本身。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    /// 零宽族正当成员（裁定不处理，实样 0）：
    /// ZWJ 拼合 emoji 与 ⚠️ 的 FE0F 选择符都
    /// 是正当排版，逐字不动
    func testEmojiJoinersUntouched() {
        let text = "家庭 👨‍👩‍👧 与提醒 ⚠️ 照旧。"
        XCTAssertEqual(CitationMarker.strip(in: text), text)
    }

    /// 幂等（扩族后）：混族文本剥一遍后再剥逐
    /// 字不变
    func testIdempotentAfterSweep() {
        let text = "甲。\(span2)【turn2search0】\u{E001}乙。"
        let once = CitationMarker.strip(in: text)
        XCTAssertEqual(once, "甲。乙。")
        XCTAssertEqual(CitationMarker.strip(in: once), once)
    }

    // MARK: - 接线（括号形落定链）

    /// 落定路接线钉（扩族）：EntryScanMemo 扫
    /// 描链产出的呈现正文已剥括号形引用
    func testScansChainStripsLenticular() {
        let content = "结论如下。【turn2search0†L1】\n后文照旧。"
        let scans = EntryScanMemo.scans(
            entryID: UUID(), content: content,
            remoteImagePaths: []
        )
        XCTAssertEqual(
            scans.text,
            "结论如下。\n后文照旧。"
        )
    }
}
