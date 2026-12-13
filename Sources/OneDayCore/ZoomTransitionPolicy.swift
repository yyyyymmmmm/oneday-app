import Foundation

/// 共享元素转场需要可用的来源视图。来源已回收或开启了减弱动态效果时，使用标准转场。
public enum ZoomTransitionDecision: Equatable {
    /// 启用系统 zoom 转场（自源视图长出）
    case zoom
    /// 标准呈现（系统默认转场，不做共享元素放大）
    case standard
}

public enum ZoomTransitionPolicy {
    public static func decide(
        reduceMotion: Bool,
        sourceAvailable: Bool
    ) -> ZoomTransitionDecision {
        if reduceMotion { return .standard }
        return sourceAvailable ? .zoom : .standard
    }
}
