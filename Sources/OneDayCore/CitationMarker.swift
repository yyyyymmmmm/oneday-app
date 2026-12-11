import Foundation

/// 模型标注族剥离（2026-12-02，用户真机截图
/// 报障＋同日横扫扩族）：带搜索的中转模型在正
/// 文里夹的引用标注原样上屏——私有区定界形以
/// Unicode 私有区字符定界（`〈E200〉cite
/// 〈E202〉turn2search0〈E201〉`，E200 起、
/// E202 分隔引用名、E201 止），手机字体无私
/// 有区字形，上屏成方框 □＋「cite turn…」乱
/// 码字（NAS state.db 原始字节已坐实）。病在
/// 客户端文本管线不认识这族标注——本件在呈现
/// 层收口，落点两路共用本函
/// 数：落定路 EntryScanMemo 扫描链首、直播路
/// ChatView 发布单点。
///
/// 横扫证据（2026-12-02，NAS state.db 助手
/// 消息 644 条全量普查）与逐族裁定：
/// - 私有区跨度（E200…E201）：实样 3 跨／2
///   条（会话 oneday-main-60a6…）——整段删除
///   （引用名对用户无意义、无来源列表可指，
///   不做芯片、不留痕）；未闭合跨度从 E200
///   起扣到文末（直播暂扣、终局丢弃）。
/// - 私有区其余码点（E000–F8FF 与补充私有
///   区）：实样 0——防御处理：落单残字一律清
///   除。私有区无任何标准字形，上屏必为方
///   框；全库普查正常正文零含私有区。
/// - 中文括号形引用（【…turn 令牌…】）：助
///   手正文实样 0（【】在助手正文总出现亦为
///   0）——防御处理：仅当括号内含完整 turn
///   令牌（turn＋数字＋search/news/open）才
///   整段剥离；令牌是唯一锚，【提示】类正当
///   括号与括号外的裸令牌一律不动。流式半
///   截：令牌已完整而 】未到时暂扣；令牌尚
///   是前缀且在文末时同样暂扣（纯函数逐快
///   照重算，形态一破即释放）。
/// - 裸露 turn 令牌（无定界）：实样 0（跨内
///   5 处、裸露 0）——不处理：会话 local-
///   cea7… 里 `cite turn…` 是讨论本修复的正
///   当正文，裸剥必误伤（钉测钉死此界）。
/// - † 脚注形：实样 0——不单独处理：† 是正
///   当排版符号；含 † 且含 turn 令牌的括号
///   形已被括号形规则覆盖。
/// - 思考/工具 XML 残片（<thinking>、
///   <invoke>、antml: 等）：实样 0——不处
///   理：正文正当含尖括号令牌有实证（命令
///   示例里的 <name>、<keywords> 各 1），剥
///   标签必误伤。
/// - HTML 标签/实体（<br>、&nbsp; 等）：实
///   样 0——不处理，理由同上。
/// - 零宽/不可见字符（U+200B/FEFF/2060
///   等）：实样 0（仅 U+FE0F×1，是 ⚠️ 的表
///   情变体选择符，正当）——不处理：本族含
///   正当成员（ZWJ 拼合 emoji、ZWNJ 影响
///   波斯/阿拉伯文排版、FE0F 选择符），无
///   样本不造规则。
///
/// 通则：代码围栏（```）内是原文呈现、不剥
/// 离（与 §146/§136 围栏口径一致）；行内代
/// 码不另设保护——先例两件都只认围栏，本件
/// 同口径。删除只收拾残留：被剥行内双空格
/// 压单空格、中文标点前的残留空格摘除、纯
/// 标注行整行摘除、空行按 collapseBlankRuns
/// 同法收拾；无标注时原文逐字返回，不动存
/// 量消息分毫。
public enum CitationMarker {
    private static let spanOpen: Unicode.Scalar = Unicode.Scalar(0xE200)!
    private static let spanClose: Unicode.Scalar = Unicode.Scalar(0xE201)!
    private static let bracketOpen: Unicode.Scalar = "【"
    private static let bracketClose: Unicode.Scalar = "】"

    /// 私有区（BMP＋补充面）：无标准字形，上
    /// 屏必为方框——E200/E201/E202 是定界三
    /// 件，其余码点作落单残字清
    private static func isPrivateUse(
        _ value: UInt32
    ) -> Bool {
        (0xE000...0xF8FF).contains(value)
            || (0xF0000...0xFFFFD).contains(value)
            || (0x100000...0x10FFFD).contains(value)
    }

    /// 剥离正文中的标注跨度与残字；无标注时原
    /// 文逐字返回（快速路径先判，全量正常文本
    /// 零成本零改动）
    public static func strip(in text: String) -> String {
        let hasPrivateUse = text.unicodeScalars
            .contains { isPrivateUse($0.value) }
        // 括号形候选粗筛：【 与 turn 同在才进慢
        // 路，是否成跨由扫描内令牌锚精判；流式
        // 半截（文末 【 后只跟 turn 前缀、turn
        // 本身还没拼全）粗筛同样放行
        let hasBracketCandidate: Bool = {
            guard text.contains("【") else {
                return false
            }
            if text.contains("turn") { return true }
            guard let lastOpen = text.lastIndex(
                of: "【"
            ) else {
                return false
            }
            let tail = text[
                text.index(after: lastOpen)...
            ]
            return isTurnCitationPrefix(String(tail))
        }()
        guard hasPrivateUse || hasBracketCandidate
        else {
            return text
        }
        let lines = text.components(separatedBy: "\n")
        // 文末行下标（尾换行产生的空尾元不算）
        var lastContent = lines.count - 1
        if lastContent > 0, lines[lastContent].isEmpty {
            lastContent -= 1
        }
        var kept: [String] = []
        var inFence = false
        var inSpan = false
        var inBracket = false
        var changed = false
        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(
                in: .whitespaces
            )
            if trimmed.hasPrefix("```") {
                // 围栏界线：跨度不跨围栏——未闭合
                // 跨度在此截断丢弃，围栏行原样
                inSpan = false
                inBracket = false
                inFence.toggle()
                kept.append(rawLine)
                continue
            }
            if inFence {
                kept.append(rawLine)
                continue
            }
            let result = stripLine(
                rawLine,
                inSpan: inSpan,
                inBracket: inBracket,
                isTextEnd: index == lastContent
            )
            inSpan = result.inSpan
            inBracket = result.inBracket
            if result.changed {
                changed = true
                if result.text.trimmingCharacters(
                    in: .whitespaces
                ).isEmpty,
                   !trimmed.isEmpty {
                    // 纯标注行：整行摘除，空行增生
                    // 由末尾 collapseBlankRuns 收拾
                    continue
                }
            }
            kept.append(result.text)
        }
        guard changed else { return text }
        return collapseBlankRuns(
            kept.joined(separator: "\n")
        )
    }

    /// 单行标量扫描：私有区跨度内全丢（E201
    /// 闭合），括号形跨度内全丢（】闭合），两
    /// 类跨度状态都可跨行带回（行尾未闭合续丢
    /// 或直播文末整段丢弃）；跨度外的私有区标
    /// 量一律作落单残字丢、余字原样。被剥过的
    /// 行再走残留收拾
    private static func stripLine(
        _ line: String,
        inSpan: Bool,
        inBracket: Bool,
        isTextEnd: Bool
    ) -> (
        text: String, changed: Bool,
        inSpan: Bool, inBracket: Bool
    ) {
        let scalars = Array(line.unicodeScalars)
        var out = String.UnicodeScalarView()
        var inSpan = inSpan
        var inBracket = inBracket
        var changed = false
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if inSpan {
                changed = true
                if scalar == spanClose {
                    inSpan = false
                }
                index += 1
                continue
            }
            if inBracket {
                changed = true
                if scalar == bracketClose {
                    inBracket = false
                }
                index += 1
                continue
            }
            if scalar == spanOpen {
                inSpan = true
                changed = true
                index += 1
                continue
            }
            if isPrivateUse(scalar.value) {
                // 落单残字（E201/E202 无起头与其
                // 余私有区码点）：清除
                changed = true
                index += 1
                continue
            }
            if scalar == bracketOpen {
                let rest = scalars[(index + 1)...]
                if let closeOffset = rest.firstIndex(
                    of: bracketClose
                ) {
                    // 同行闭合：括号内含完整 turn
                    // 令牌才整段剥，否则正当括号
                    // 原样（只推进一格，内文照常扫）
                    let inner = rest[
                        ..<closeOffset
                    ]
                    if hasCompleteTurnToken(
                        string(from: inner)
                    ) {
                        changed = true
                        index = closeOffset + 1
                        continue
                    }
                    out.append(scalar)
                    index += 1
                    continue
                }
                if hasCompleteTurnToken(
                    string(from: rest)
                ) {
                    // 令牌已完整而 】未到：跨行跨
                    // 度，自此扣到 】（或文末丢弃）
                    changed = true
                    inBracket = true
                    index = scalars.count
                    continue
                }
                if isTextEnd,
                   isTurnCitationPrefix(
                       string(from: rest)
                   ) {
                    // 流式半截：令牌尚是前缀且已到
                    // 文末——暂扣本段，不置跨行态
                    // （纯函数逐快照重算，下一快照
                    // 形态坐实或破灭再定）
                    changed = true
                    index = scalars.count
                    continue
                }
                out.append(scalar)
                index += 1
                continue
            }
            out.append(scalar)
            index += 1
        }
        guard changed else {
            return (line, false, inSpan, inBracket)
        }
        return (
            tidyStrippedLine(String(out)), true,
            inSpan, inBracket
        )
    }

    private static func string(
        from scalars: ArraySlice<Unicode.Scalar>
    ) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// 完整 turn 令牌：turn＋至少一位数字＋
    /// search/news/open 关键词（尾随位数不限）
    /// ——中转引用名的唯一锚
    private static func hasCompleteTurnToken(
        _ text: String
    ) -> Bool {
        var searchFrom = text.startIndex
        while let hit = text.range(
            of: "turn",
            range: searchFrom..<text.endIndex
        ) {
            var cursor = hit.upperBound
            var digits = 0
            while cursor < text.endIndex,
                  text[cursor].isNumber {
                cursor = text.index(after: cursor)
                digits += 1
            }
            if digits > 0 {
                let tail = text[cursor...]
                for keyword in ["search", "news", "open"]
                where tail.hasPrefix(keyword) {
                    return true
                }
            }
            searchFrom = hit.upperBound
        }
        return false
    }

    /// 令牌前缀（流式半截判）：整串恰是完整令
    /// 牌的前缀——turn 本身的前缀，或 turn＋数
    /// 字＋关键词前缀（可为全词）＋纯数字尾；
    /// 混入任何其他字符即不是
    private static func isTurnCitationPrefix(
        _ text: String
    ) -> Bool {
        guard !text.isEmpty else { return false }
        if "turn".hasPrefix(text) { return true }
        guard text.hasPrefix("turn") else {
            return false
        }
        var cursor = text.index(
            text.startIndex, offsetBy: 4
        )
        var digits = 0
        while cursor < text.endIndex,
              text[cursor].isNumber {
            cursor = text.index(after: cursor)
            digits += 1
        }
        guard digits > 0 else { return false }
        let rest = text[cursor...]
        if rest.isEmpty { return true }
        for keyword in ["search", "news", "open"] {
            if keyword.hasPrefix(String(rest)) {
                return true
            }
            if rest.hasPrefix(keyword) {
                let tail = rest.dropFirst(keyword.count)
                if tail.allSatisfy({ $0.isNumber }) {
                    return true
                }
            }
        }
        return false
    }

    /// 剥离残留收拾（只对被剥过的行）：行内连续
    /// 空格/制表符压成单个空格（行首缩进原样不
    /// 动）、中文标点前的残留空格摘除、行尾空白
    /// 修剪。不新造排版，只清删除留下的痕
    private static func tidyStrippedLine(
        _ line: String
    ) -> String {
        let chars = Array(line)
        var out: [Character] = []
        var index = 0
        while index < chars.count,
              chars[index] == " " || chars[index] == "\t" {
            out.append(chars[index])
            index += 1
        }
        var pendingSpace = false
        while index < chars.count {
            let ch = chars[index]
            if ch == " " || ch == "\t" {
                pendingSpace = true
                index += 1
                continue
            }
            if pendingSpace {
                if !"，。；：！？、）】」』".contains(ch) {
                    out.append(" ")
                }
                pendingSpace = false
            }
            out.append(ch)
            index += 1
        }
        return String(out)
    }

    /// 摘行后的空行收拾：三连以上换行压成一个
    /// 空行，首尾空白与换行修剪
    private static func collapseBlankRuns(
        _ text: String
    ) -> String {
        var result = text
        while result.contains("\n\n\n") {
            result = result.replacingOccurrences(
                of: "\n\n\n", with: "\n\n"
            )
        }
        return result.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
    }
}
