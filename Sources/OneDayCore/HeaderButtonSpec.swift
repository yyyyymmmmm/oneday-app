import Foundation

/// 顶栏按钮的尺寸、图标和点击区域规范。
public enum HeaderButtonSpec {
    /// 玻璃圆钮视觉直径（2026-11-27：40→44，对齐 iOS 标准）
    public static let diameter: CGFloat = 44
    /// 字形字号（与直径成对校准；字重 0.3.7 卡 19 改
    /// regular——§22.5 框架图标令牌，规格只管几何；
    /// 2026-11-27：20→22，保持字形/圆比 0.50）
    public static let glyphPointSize: CGFloat = 22
    /// 字形/圆比（校准带 0.45–0.55，Muse 量测 ≈0.48）
    public static var glyphRatio: CGFloat {
        glyphPointSize / diameter
    }
}
