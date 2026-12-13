import Foundation
import SwiftUI

// 图标扇形轮播的几何与命中测试。布局参考 stringers.io 的 Arc Card Deck Fan Picker。
enum ArcFanMotion {
    /// 弧元素间角距（rad）
    static let stepAngle: Double = 0.100
    /// 弧顶两侧额外张开档数（形成 V 形缺口）
    static let part: Double = 1.0
    /// 弹起距离占图标高的比例
    static let liftFraction: Double = 0.47
    static let projectionFactor: Double = 0.75
}

/// 弧面几何（参考 Deck.layout）。图标 size 即参考里的牌面宽 cardW，
/// 因此 unit＝size/0.32，弧半径 R＝unit·1.25（参考原式）
struct ArcFanGeometry {
    let width: CGFloat
    let size: CGFloat

    /// 参考 unit = cardW / 0.32
    var unit: Double { Double(size) / 0.32 }
    /// 弧半径 R = unit · 1.25
    var radius: Double { unit * 1.25 }
    /// 相邻卡的真实横向步距：取「弧顶在档时右邻卡与弧顶卡的中心距」。
    /// 不能用 radius·stepAngle——part=1 让两卡之间再张一档，
    /// 实际角距约 0.199rad，按 0.1 换算会让拖拽手感只有一半行程。
    var stepWidth: CGFloat {
        let e = 1 + ArcFanMotion.part * tanh(2.5)
        return CGFloat(radius * sin(e * ArcFanMotion.stepAngle))
    }
    /// 可见画布高度：弧顶卡整张（含 0.47·size 弹起）＋两侧邻卡下半身。
    /// 旧式 radius＋size×1.07 在本页 size≈160 时算出 800pt 画布，
    /// 远超页面能给的高度；卡片溢出画布又被父层截断，真机只剩上半截
    /// （2026-12-06 真机报障：图标看不到）。改为按卡高定标尺。
    var canvasHeight: CGFloat { CGFloat(Double(size) * 1.85) }
    /// 弧心（画布坐标）：半径 R≈3.9·size，弧心必须沉到画布之下，
    /// 才能让弧顶卡顶边落在 0.06·size 的余量处。旧口径
    /// center.y＝canvasHeight−0.3·size 把整排卡顶出画布。
    var center: CGPoint {
        CGPoint(
            x: width / 2,
            y: CGFloat(Double(radius) + Double(size) * (ArcFanMotion.liftFraction + 0.58))
        )
    }
}

/// 单卡在弧上的位置与姿态
struct ArcFanPlacement {
    var center: CGPoint
    var angle: Double
    var scale: CGFloat
    var opacity: Double
    var z: Double
}

extension ArcFanGeometry {
    /// 参考 smooth(a,b,x)
    static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 参考 bump：距离 0 处为 1，≥1 槽归零
    static func bump(_ distance: Double) -> Double {
        1 - smooth(0.18, 1.0, abs(distance))
    }

    /// 第 index 张卡在 progress 处的姿态（纯函数，逐帧由 progress 驱动）
    static func placement(index: Int, progress: Double, geometry g: ArcFanGeometry) -> ArcFanPlacement {
        let d = Double(index) - progress
        // 翅膀绕弧顶张开，弧顶卡留出 V 形缺口
        let e = d + ArcFanMotion.part * tanh(2.5 * d)
        let ang = e * ArcFanMotion.stepAngle
        let lift = bump(d)
        let R = g.radius + Double(g.size) * ArcFanMotion.liftFraction * lift
        let cx = Double(g.center.x) + R * sin(ang)
        let cy = Double(g.center.y) - R * cos(ang)
        let visible = abs(ang) <= 0.80
        return ArcFanPlacement(
            center: CGPoint(x: cx, y: cy),
            angle: ang,
            scale: CGFloat(1 + 0.03 * max(0, lift)),
            opacity: visible ? 1 : 0,
            // 外层先画、弧顶最后盖上（参考 outside-in stacking）
            z: 10 - abs(d)
        )
    }

    /// 点按命中：逆旋转到卡局部坐标后判断是否落在卡面内
    static func hitIndex(
        at point: CGPoint, progress: Double,
        geometry g: ArcFanGeometry, cardCount: Int, reduceMotion: Bool = false
    ) -> Int? {
        var best: (index: Int, z: Double)?
        for i in 0..<cardCount {
            let p = placement(index: i, progress: progress, geometry: g)
            guard p.opacity > 0.5 else { continue }
            let dx = Double(point.x - p.center.x), dy = Double(point.y - p.center.y)
            let angle = reduceMotion ? 0 : -p.angle
            let ca = cos(angle), sa = sin(angle)
            let lx = (dx * ca - dy * sa) / Double(p.scale)
            let ly = (dx * sa + dy * ca) / Double(p.scale)
            let half = Double(g.size) / 2
            if abs(lx) <= half, abs(ly) <= half,
               best == nil || p.z > best!.z {
                best = (i, p.z)
            }
        }
        return best?.index
    }
}
