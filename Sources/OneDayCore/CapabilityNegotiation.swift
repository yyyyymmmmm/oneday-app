import Foundation

/// Dashboard 返回的数据只影响可选功能。没有声明时保留未知状态。
public enum CapabilityAvailability: Equatable, Sendable {
    case available
    case unavailable
    case unknown
}

public enum CapabilityNegotiation {
    /// #22 选择框（部署包 1.12.0 占位，总表 203）：
    /// features.options_card 布尔旗标；能力面已取到
    /// 而旗标缺失/为假＝服务端未发布此能力（非未知）
    public static func optionsCardAvailability(
        _ capabilities: CapabilitiesResponse?
    ) -> CapabilityAvailability {
        guard let capabilities else { return .unknown }
        return capabilities.optionsCardSupported == true
            ? .available
            : .unavailable
    }

    /// #21 设置注册表（AI 自主设置权一期，DESIGN
    /// §437）：features.settings_registry 布尔旗标——
    /// 亮＝设置面按注册表渲染、假＝服务端未发布此能
    /// 力（回落内置目录，非未知）；能力面没取到/旗标
    /// 缺失＝unknown，消费方同按回落处理（行为不变）
    public static func settingsRegistryAvailability(
        _ capabilities: CapabilitiesResponse?
    ) -> CapabilityAvailability {
        guard let flag = capabilities?.featureFlag("settings_registry")
        else { return .unknown }
        return flag ? .available : .unavailable
    }

    /// #19 AI 自反应（部署包 1.8.0，DESIGN §432）：
    /// features.self_reactions 布尔旗标；能力面已
    /// 取到而旗标缺失/为假＝服务端未发布此能力
    /// （非未知），与 #14 同口径
    public static func selfReactionsAvailability(
        _ capabilities: CapabilitiesResponse?
    ) -> CapabilityAvailability {
        guard let capabilities else { return .unknown }
        return capabilities.selfReactionsSupported == true
            ? .available
            : .unavailable
    }
}
