import Foundation

/// 智能体屏上名（0.6.1，用户真机点名）：全 App 标题
/// 位（抽屉名/聊天胶囊/活动页大标题）只认一个来源
/// ——soul/identity 里取得到的身份名，取不到回落
/// 「Hermes」。旧口径拿档案（profile）名翻译当标题
/// （default→「默认档案」）：档案是配置实体、不是
/// 智能体身份，「默认档案」自此退出一切标题位
/// （档案管理页内的实体名不在此列）。
public enum AgentName {
    /// 服务器没有提供身份名时使用默认名称 Hermes。客户端的品牌名称单独本地化。
    public static let fallback = "Hermes"

    /// 结构／模板词黑名单：soul 一级标题常是章节名
    /// 而非身份名（「# SOUL.md」「# 我是谁」模板节），
    /// 命中即不取——上次误把「我是谁」当显示名的根因
    private static let structuralHeadings: Set<String> = [
        "soul", "soul.md", "灵魂", "人设", "身份",
        "identity", "persona", "about", "profile",
        "我是谁", "who am i", "whoami", "关于我",
        "自我介绍", "简介", "introduction", "overview",
        "核心", "原则", "边界", "values", "boundaries",
    ]

    /// 从 soul／IDENTITY 全文提取身份名（优先级）：
    /// 1) 显式键 `名字: 大宝`（IDENTITY.md，最可信）
    /// 2) 头部一级标题 `# 大宝`（名的真源：App 改名
    ///    写穿口径、SOUL 一级标题即身份名）
    /// 3) 自称句 `我是大宝` / `我叫大宝`（无可用标
    ///    题时才兜底——自称句跟的常是角色自述，如
    ///    「我是常驻代理」，不是名，曾压过标题误取）
    /// 只扫前 16 个非空行；模板节标题一律跳过
    public static func resolve(soulContent: String?) -> String {
        guard let soulContent else { return fallback }
        let lines = nonEmptyLines(soulContent, limit: 16)
        if let labeled = firstLabeledName(in: lines) {
            return labeled
        }
        if let titled = firstHeadingName(in: lines) {
            return titled
        }
        if let spoken = firstSpokenName(in: lines) {
            return spoken
        }
        return fallback
    }

    /// 是否解析出了真身份名（非回落）
    public static func hasResolvedName(in content: String?) -> Bool {
        resolve(soulContent: content) != fallback
    }

    private static func nonEmptyLines(
        _ content: String, limit: Int
    ) -> [String] {
        var lines: [String] = []
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            lines.append(trimmed)
            if lines.count >= limit { break }
        }
        return lines
    }

    private static func firstHeadingName(in lines: [String]) -> String? {
        // 放宽到前 8 个非空行：模板常把「# 我是谁」
        // 放第一行，真名 `# 大宝` 可能在更下面
        for (index, trimmed) in lines.enumerated() {
            if index >= 8 { break }
            guard trimmed.hasPrefix("# ") else { continue }
            let candidate = trimmed.dropFirst(2)
                .trimmingCharacters(in: .whitespaces)
            if let name = acceptableName(candidate) { return name }
        }
        return nil
    }

    private static func firstLabeledName(in lines: [String]) -> String? {
        let prefixes = ["名字", "名称", "昵称", "name", "display_name", "display name"]
        for trimmed in lines {
            let lower = trimmed.lowercased()
            for prefix in prefixes {
                let p = prefix.lowercased()
                guard lower.hasPrefix(p) else { continue }
                var rest = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix(":") || rest.hasPrefix("：") {
                    rest = String(rest.dropFirst())
                        .trimmingCharacters(in: .whitespaces)
                }
                // `名字: 大宝` / `- 名字：大宝`
                if rest.hasPrefix("-") {
                    rest = String(rest.dropFirst())
                        .trimmingCharacters(in: .whitespaces)
                }
                if let name = acceptableName(rest) { return name }
            }
            // 列表行：`- 名字: 大宝`
            if trimmed.hasPrefix("-") || trimmed.hasPrefix("*") {
                let body = trimmed.dropFirst()
                    .trimmingCharacters(in: .whitespaces)
                if let nested = firstLabeledName(in: [body]) {
                    return nested
                }
            }
        }
        return nil
    }

    private static func firstSpokenName(in lines: [String]) -> String? {
        let starters = ["我是", "我叫", "本名", "称呼我"]
        for trimmed in lines.prefix(10) {
            // 整行就是模板问句「我是谁」——不是自称名
            if structuralHeadings.contains(trimmed.lowercased()) {
                continue
            }
            for starter in starters {
                guard trimmed.hasPrefix(starter) else { continue }
                var rest = String(trimmed.dropFirst(starter.count))
                    .trimmingCharacters(in: .whitespaces)
                // 截到句读或括号前
                if let cut = rest.firstIndex(where: {
                    "。．.：:、，,；;！!？?（）()【】[]".contains($0)
                }) {
                    rest = String(rest[..<cut])
                        .trimmingCharacters(in: .whitespaces)
                }
                // 「我是谁」→ rest=谁，疑问代词不当名
                if interrogativeTokens.contains(rest) { continue }
                if let name = acceptableName(rest) { return name }
            }
        }
        return nil
    }

    private static let interrogativeTokens: Set<String> = [
        "谁", "哪", "哪儿", "哪里", "什么", "啥",
        "who", "what", "which",
    ]

    private static func acceptableName(_ raw: String) -> String? {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
              candidate.count <= 20,
              !candidate.contains(where: {
                  "。．.：:、，,；;！!？?#".contains($0)
              }),
              !structuralHeadings.contains(candidate.lowercased()),
              !interrogativeTokens.contains(candidate)
        else { return nil }
        return candidate
    }
}

/// 改名校验失败（§383 包一）：与 identity 桥
/// _validate_new_name 逐条同口径——改名迁直连
/// 后校验责任在 App 侧，规则不许漂移（桥侧注
/// 记自明「与 App 解析口径一致」，双向镜像）
public enum AgentNameWriteError: Error, Equatable, Sendable {
    case empty
    case tooLong
    case punctuation
    case structural
    case illegalCharacter
}

extension AgentName {
    /// 改名校验（桥 _validate_new_name 镜像）：
    /// 去首尾空白后非空、≤20 字（按 unicode 标
    /// 量计，与桥 len() 同口径）、不含句读标点、
    /// 不是结构词、不含 # 与控制符；通过回校验
    /// 后的名（已去首尾空白）
    public static func validatedNewName(
        _ raw: String
    ) throws -> String {
        let name = raw.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !name.isEmpty else {
            throw AgentNameWriteError.empty
        }
        guard name.unicodeScalars.count <= 20 else {
            throw AgentNameWriteError.tooLong
        }
        guard !name.contains(where: {
            "。．.：:、，,；;！!？?".contains($0)
        }) else {
            throw AgentNameWriteError.punctuation
        }
        guard !structuralHeadings.contains(name.lowercased())
        else {
            throw AgentNameWriteError.structural
        }
        guard !name.contains("#"),
              !name.unicodeScalars.contains(where: {
                  $0.value < 32
              })
        else {
            throw AgentNameWriteError.illegalCharacter
        }
        return name
    }

    /// 身份标题行在否（窗口与 resolve 同：前 3
    /// 个非空行内首个 `# ` 一级标题行）
    public static func hasIdentityTitle(
        in soulContent: String
    ) -> Bool {
        identityTitleIndex(
            in: soulContent.components(separatedBy: "\n")
        ) != nil
    }

    /// 标题行手术（桥 _find_title_line＋_set_
    /// name 镜像）：窗口内有标题行则整行替换为
    /// `# {name}`，无则在全文首行插入；正文其
    /// 余逐字不动。写后自验 resolve(新全文) ==
    /// name，不成立回 nil（调用方不许落盘）
    public static func applyingNewName(
        _ name: String, to soulContent: String
    ) -> String? {
        var lines = soulContent.components(separatedBy: "\n")
        if let index = identityTitleIndex(in: lines) {
            lines[index] = "# \(name)"
        } else {
            lines.insert("# \(name)", at: 0)
        }
        let updated = lines.joined(separator: "\n")
        guard resolve(soulContent: updated) == name else {
            return nil
        }
        return updated
    }

    /// 标题行窗口扫描（与 resolve 的窗口逐条同
    /// 口径：数非空行、超过 3 行即出窗）
    private static func identityTitleIndex(
        in lines: [String]
    ) -> Int? {
        var contentLines = 0
        for (index, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(
                in: .whitespaces
            )
            if trimmed.isEmpty { continue }
            contentLines += 1
            if contentLines > 3 { return nil }
            if trimmed.hasPrefix("# ") { return index }
        }
        return nil
    }
}
