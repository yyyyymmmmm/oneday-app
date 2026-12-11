import Foundation

/// 设备数据集名册与权限映射。同步副本制已整删
/// （假动作扫查 1.4：桥全桩＋假成功回执，入口与
/// 控制器/日志/健康面同批退役）——设备数据现读
/// 现回（插件 device lease＋本机上下文注入），不
/// 再有副本、批次、回执与同步日志。本文件只留仍
/// 被真路消费的两件：记录型数据集名册（日历/提
/// 醒，权限对齐用）与权限开关纯映射。

public enum DeviceSyncDataset: String, CaseIterable, Identifiable, Sendable, Codable {
    case calendar
    case reminders

    public var id: String { rawValue }

    /// 对应的连接器数据源
    public var sourceID: DeviceSourceID {
        switch self {
        case .calendar: return .calendar
        case .reminders: return .reminders
        }
    }

    public static func fromSource(
        _ source: DeviceSourceID
    ) -> DeviceSyncDataset? {
        switch source {
        case .calendar: return .calendar
        case .reminders: return .reminders
        case .location: return nil
        }
    }

    public var label: String { label(locale: AppLocale.uiLocale) }

    public func label(locale: Locale) -> String {
        switch self {
        case .calendar: return L10n.string("日历", locale: locale)
        case .reminders: return L10n.string("提醒事项", locale: locale)
        }
    }
}

public enum DeviceSyncPermissionAction: Equatable, Sendable {
    case requestPermission
    case openSettings
    case alreadyOn
}

/// 权限开关语义的纯映射：开关绑的就是系统权限本
/// 身——显示永远回读真实状态，智能体供给只看这
/// 一件事（权限可用即可查；权限关＝完全停供）。
public enum DeviceSyncControl {
    /// 开关呈开还是关：只认真实权限状态，不认任
    /// 何本地偏好
    public static func switchIsOn(
        _ permission: DevicePermissionState
    ) -> Bool {
        permission.isUsable
    }

    /// 智能体能不能用这一件：与开关同源——权限
    /// 可用即可查；权限关即完全停供
    public static func agentCanQuery(
        permission: DevicePermissionState
    ) -> Bool {
        permission.isUsable
    }

    /// 用户把开关拨到「开」
    public static func toggleOnAction(
        for permission: DevicePermissionState
    ) -> DeviceSyncPermissionAction {
        switch permission {
        case .granted, .limited: return .alreadyOn
        case .notDetermined: return .requestPermission
        case .writeOnly, .denied, .restricted: return .openSettings
        case .notApplicable:
            // 数据集永不取此态（无系统权限的件不在
            // 名册内）；臂仅为穷尽——无系统门可求，
            // 视同已开
            return .alreadyOn
        }
    }

    /// 用户把开关拨到「关」：跳系统设置
    public static func toggleOffAction(
    ) -> DeviceSyncPermissionAction {
        .openSettings
    }
}
