import Foundation

// MARK: - 符号动效登记册。接入位置和数量由 Scripts/ci/check_symbol_motion.py 核对。

/// 符号动效接入点类别
public enum SymbolMotionKind: Sendable {
    /// 两状态形变（规矩 1：发送↔停止类）
    case morphReplace
    /// 一次性反馈位置的原生形变占位（规矩 2 位置）
    case feedbackReplace
    /// 状态指示形变（展开/收起 chevron 类）
    case stateIndicator
}

/// 登记状态
public enum SymbolMotionStatus: Sendable {
    /// 白名单内、现行有效
    case registered
    /// 白名单外存量：已入账待裁，不许扩散、待 UI 批
    /// 或用户裁决去留
    case legacyPendingRuling
}

/// 一条登记＝一个真实代码接入点
public struct SymbolMotionSite: Sendable {
    public let id: String
    public let file: String
    public let component: String
    public let kind: SymbolMotionKind
    public let status: SymbolMotionStatus
    /// Reduce Motion 降级形态（动效宪法 M8）
    public let reduceMotion: String
}

public enum SymbolMotionRegistry {
    public static let sites: [SymbolMotionSite] = [
        SymbolMotionSite(
            id: "SM-1",
            file: "Sources/OneDayApp/ChatView.swift",
            component: "发送舱圆盘键 发送↑↔停止■",
            kind: .morphReplace,
            status: .registered,
            reduceMotion: "系统符号过渡自理（平台行为）"
        ),
        SymbolMotionSite(
            id: "SM-2",
            file: "Sources/OneDayDesign/Components.swift",
            component: "CopyButton 复制 doc.on.doc↔对勾（§14 条 10，2.5 秒自隐）",
            kind: .feedbackReplace,
            status: .registered,
            reduceMotion: "系统符号过渡自理（平台行为）"
        ),
        SymbolMotionSite(
            id: "SM-4",
            file: "Sources/OneDayApp/ActivityStepViews.swift",
            component: "ActivityIconMotion 运行中状态图标 .pulse 循环脉动",
            kind: .stateIndicator,
            status: .registered,
            reduceMotion: "isActive 已按 !reduceMotion 门控，Reduce Motion 时不激活"
        ),
        SymbolMotionSite(
            id: "SM-5",
            file: "Sources/OneDayApp/ActivityStepViews.swift",
            component: "ActivityIconMotion 待注意状态变化 .bounce 提醒弹跳",
            kind: .stateIndicator,
            status: .registered,
            reduceMotion: "系统符号效果自理（平台行为）"
        ),
        SymbolMotionSite(
            id: "SM-7",
            file: "Sources/OneDayApp/FeedbackView.swift",
            component: "反馈工单号复制 doc.on.doc↔对勾",
            kind: .feedbackReplace,
            status: .registered,
            reduceMotion: "系统符号过渡自理（平台行为）"
        ),
        SymbolMotionSite(
            id: "SM-13",
            file: "Sources/OneDayApp/SettingsView.swift",
            component: "设置值复制行 doc.on.doc↔对勾",
            kind: .feedbackReplace,
            status: .registered,
            reduceMotion: "系统符号过渡自理（平台行为）"
        ),
        SymbolMotionSite(
            id: "SM-14",
            file: "Sources/OneDayApp/ProcessInlineView.swift",
            component: "思考过程中的工具步骤图标单次脉动",
            kind: .stateIndicator,
            status: .registered,
            reduceMotion: "Reduce Motion 时不传入脉动步骤标识"
        ),
    ]
}
