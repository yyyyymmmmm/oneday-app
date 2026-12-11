import Foundation

/// 中枢分格注册表（DESIGN §434，用户 2026-11-24
/// 01:03 亲裁「分格本身不许写死」）：格集不再由
/// 视图层硬编码枚举决定，而是由本注册表按真回读
/// 输入裁决——有真能力才长格、没有就不长；日后
/// 新能力建成并广告能力位后，AI 只需在输入侧接上
/// 对应旗标即可加格，不用改格集代码、不用发新版
/// App 改枚举。本注册表与 §435 自主设置权课题同
/// 源（同一能力注册表：服务端 GET /v1/capabilities
/// 回读为正源，部署包 CAPABILITIES.md 为服务端半
/// 本），§435 落档时两处互引对接。
///
/// 顺序照参照大头态分段胶囊实测序：工作／审核／
/// 电脑／身份（过滤后保持相对序）。邮箱格已退役
/// （不改 Hermes、无原生收件箱数据源）。
public enum HubSegmentID: String, CaseIterable, Identifiable, Sendable {
    case work
    case audit
    case computer
    case identity

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .work: return "工作"
        case .audit: return "审核"
        case .computer: return "电脑"
        case .identity: return "身份"
        }
    }

    public var systemImage: String {
        switch self {
        case .work: return "list.bullet"
        case .audit: return "shield"
        case .computer: return "display"
        case .identity: return "touchid"
        }
    }
}

/// 注册表输入（判定单源纪律同 CapabilityNegotia-
/// tion：只收真回读/真状态，没证据按否处理，不
/// 往好处猜——僵尸禁令）。审核格曾靠硬编码
/// approvalsReadbackOK＋恒空 grants 假活（假动作
/// 扫查 2.1/1.6），两旗标整删：审核内容是本机
/// run 账本待批/已决＋官方配对，恒为真源，审核
/// 格改锚格随连通在位。
public struct HubSegmentInputs: Equatable, Sendable {
    /// 枢纽已连通（共享 store 就绪）：未连通时一格
    /// 不长，呈现层只显加载/断连态
    public var connected: Bool
    /// 云电脑通道在位（原生宿主机桌面流/文件/终
    /// 端，不经 Hermes 能力位，其注册输入为本地
    /// 通道状态，如实区别）
    public var boxConfigured: Bool

    public init(
        connected: Bool,
        boxConfigured: Bool
    ) {
        self.connected = connected
        self.boxConfigured = boxConfigured
    }

    /// 未连通缺省（呈现层任务回读前的初值）
    public static let disconnected = HubSegmentInputs(
        connected: false,
        boxConfigured: false
    )
}

public enum HubSegmentRegistry {
    /// 格集裁决（纯函数，钉测单源）：锚格＝工作＋
    /// 审核＋身份（随连通在位——台账、本机审批账
    /// 与人设是枢纽的底盘，各自有断源降级态、格
    /// 本身不假）；电脑格须通道在位。输出恒按
    /// HubSegmentID 声明序（＝参照胶囊序）。
    public static func resolve(
        _ inputs: HubSegmentInputs
    ) -> [HubSegmentID] {
        guard inputs.connected else { return [] }
        return HubSegmentID.allCases.filter { segment in
            switch segment {
            case .work, .audit, .identity:
                return true
            case .computer:
                return inputs.boxConfigured
            }
        }
    }
}
