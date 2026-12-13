import SwiftUI

/// Solid silhouette for compact Live Activities. The icon exporter uses the
/// same control points for the full color assets, previews and brand SVG.
public struct SwallowMark: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let transform = CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2)
            .scaledBy(x: side / 1254, y: side / 1254)
        return Path(Self.contours().wing.path).applying(transform)
    }

    static func contours() -> (wing: SwallowPath, rim: SwallowPath, fold: SwallowPath) {
        var wing = SwallowPath(), rim = SwallowPath(), fold = SwallowPath()
        wing.move(142, 1016)
        wing.curve(261, 948, 391, 882, 466, 821)
        wing.curve(385, 784, 249, 729, 162, 700)
        wing.leadingEdge()
        wing.curve(1030, 396, 961, 548, 870, 685)
        wing.curve(947, 603, 1025, 622, 1071, 666)
        wing.line(1114, 678)
        wing.underside()
        rim.move(162, 700)
        rim.leadingEdge()
        rim.curve(881, 544, 545, 654, 162, 700)
        fold.move(142, 1016)
        fold.curve(275, 973, 481, 980, 710, 842)
        fold.curve(871, 752, 1010, 694, 1114, 678)
        fold.underside()
        return (wing, rim, fold)
    }
}

struct SwallowPath {
    let path = CGMutablePath()
    mutating func move(_ x: Int, _ y: Int) {
        path.move(to: CGPoint(x: x, y: y))
    }
    mutating func line(_ x: Int, _ y: Int) {
        path.addLine(to: CGPoint(x: x, y: y))
    }
    mutating func curve(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: Int, _ y: Int) {
        path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
    }
    mutating func leadingEdge() { curve(493, 674, 777, 511, 1065, 209) }
    mutating func underside() {
        curve(982, 697, 960, 854, 809, 936)
        curve(607, 1052, 396, 941, 142, 1016)
    }
}
