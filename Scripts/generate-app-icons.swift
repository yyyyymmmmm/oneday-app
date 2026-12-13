// From the repository root on macOS:
// xcrun swiftc Sources/OneDayCore/{ChatTheme,TypeRoles}.swift Sources/OneDayDesign/SwallowMark.swift Scripts/generate-app-icons.swift -o /tmp/hodie-icons && /tmp/hodie-icons
// Preserve the approved information-blue master. The other appearances use the
// same three vector folds with colors from the app, without a separate palette file.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
private let assets = URL(fileURLWithPath: "App/Resources/Assets.xcassets", isDirectory: true)
private typealias Ink = UInt32

private extension UInt32 {
    func mix(_ other: Ink, _ amount: CGFloat) -> Ink {
        func component(_ shift: UInt32) -> Ink {
            let a = CGFloat(self >> shift & 255), b = CGFloat(other >> shift & 255)
            return Ink((a + (b - a) * amount).rounded()) << shift
        }
        return component(16) | component(8) | component(0)
    }

    var color: CGColor {
        CGColor(colorSpace: rgb, components: [
            CGFloat(self >> 16 & 255) / 255, CGFloat(self >> 8 & 255) / 255, CGFloat(self & 255) / 255, 1
        ])!
    }
}

private struct Palette {
    var paper: [Ink]
    var wing: [Ink]
    var rim: [Ink]
    var fold: [Ink]

    static let blue = Palette(paper: [0xFFFFFF, 0xEEEFF5],
                              wing: [0x269AFF, 0x006DFF, 0x003DCC, 0x007AFF],
                              rim: [0x1C76FF, 0xA4E1FF, 0x68B8FF],
                              fold: [0x022F83, 0x428EEF, 0x91CCFF])
    static let tinted = Palette(paper: [0x161616, 0x000000],
                                wing: [0xFFFFFF, 0xDEDEDE, 0x969696, 0xECECEC],
                                rim: [0x9A9A9A, 0xFFFFFF, 0xBBBBBB],
                                fold: [0x535353, 0xA4A4A4, 0xEEEEEE])

    static func theme(_ t: ChatTheme, dark: Bool) -> Palette {
        if t.id == "messageBlue", !dark { return .blue }
        var (base, light) = t.brandInks
        var paper = [t.backgroundLight, t.aiCardLight]
        switch t.id {
        case "plain", "layeredWhite": paper[1] = t.bubbleLight
        case "mintWhite":
            paper[1] = t.bubbleLight
            base = base.mix(0x00ADAB, 0.55)
            light = light.mix(0x6AF3E3, 0.55)
        case "graphite": light = light.mix(0x778695, 0.54)
        case "ebony": light = light.mix(0x9B7254, 0.40)
        case "silver": paper[1] = t.tintLight.mix(t.accentDark, 0.36)
        case "linenBlue": base = t.bubbleLight
        default: break
        }
        let inkPaper = ChatThemes.collections.last?.themes.contains(t) == true
        if dark {
            paper = [t.tintDark.mix(base, 0.22), t.backgroundDark.mix(0, 0.32)]
        } else if inkPaper {
            paper = [base.mix(light, 0.21), base.mix(t.backgroundDark, 0.72)]
        }
        let white: Ink = 0xFFFFFF
        let bright = dark || inkPaper
        let body = bright ? light.mix(white, dark ? 0.12 : 0.50) : base
        let edge = bright ? white : light.mix(white, 0.30)
        let crease = bright ? light.mix(base, dark ? 0.38 : 0.08) : base.mix(0, 0.30)
        return Palette(
            paper: paper,
            wing: [body.mix(edge, 0.58), body, crease, body.mix(edge, 0.20)],
            rim: [body, edge, body.mix(edge, 0.50)],
            fold: [base.mix(0, 0.42), bright ? light.mix(base, 0.32) : base.mix(light, 0.60), edge]
        )
    }
}

private extension SwallowPath {
    var svg: String {
        var commands = [String]()
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            func pt(_ i: Int) -> String { "\(Int(element.points[i].x)) \(Int(element.points[i].y))" }
            switch element.type {
            case .moveToPoint: commands.append("M " + pt(0))
            case .addLineToPoint: commands.append("L " + pt(0))
            case .addCurveToPoint: commands.append("C " + pt(0) + " " + pt(1) + " " + pt(2))
            default: preconditionFailure("Unexpected path segment")
            }
        }
        return commands.joined(separator: " ")
    }
}

private struct Layer {
    let name: String
    let shape: SwallowPath
    let start: CGPoint
    let end: CGPoint
    let stops: [CGFloat]
    let colors: [Ink]
}

private func layers(_ p: Palette) -> [Layer] {
    let (wing, rim, fold) = SwallowMark.contours()
    return [
        Layer(name: "wing", shape: wing, start: CGPoint(x: 654, y: 359), end: CGPoint(x: 786, y: 918),
              stops: [0, 0.46, 0.72, 1], colors: p.wing),
        Layer(name: "rim", shape: rim, start: CGPoint(x: 395, y: 661), end: CGPoint(x: 1065, y: 209),
              stops: [0, 0.56, 1], colors: p.rim),
        Layer(name: "fold", shape: fold, start: CGPoint(x: 763, y: 779), end: CGPoint(x: 829, y: 952),
              stops: [0, 0.46, 1], colors: p.fold)
    ]
}

private func canvas(_ size: Int) -> CGContext {
    CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
              space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}

private func render(_ palette: Palette) -> CGImage {
    let ctx = canvas(1024)
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1024.0 / 1254, y: -1024.0 / 1254)
    func paint(_ colors: [Ink], _ stops: [CGFloat], _ start: CGPoint, _ end: CGPoint) {
        let gradient = CGGradient(colorsSpace: rgb, colors: colors.map(\.color) as CFArray, locations: stops)!
        ctx.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    paint(palette.paper, [0, 1], CGPoint(x: 627, y: 90), CGPoint(x: 627, y: 1254))
    for layer in layers(palette) {
        ctx.saveGState()
        ctx.addPath(layer.shape.path)
        ctx.clip()
        paint(layer.colors, layer.stops, layer.start, layer.end)
        ctx.restoreGState()
    }
    return ctx.makeImage()!
}

private func export(_ image: CGImage, to url: URL, size: Int = 1024) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    if size == image.width {
        CGImageDestinationAddImage(dest, image, nil)
    } else {
        let ctx = canvas(size)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    }
    precondition(CGImageDestinationFinalize(dest), "Could not write \(url.path)")
}

private func writeSVG() throws {
    var defs = "", paths = ""
    for l in layers(.blue) {
        defs += "    <linearGradient id=\"\(l.name)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(l.start.x)\" y1=\"\(l.start.y)\" x2=\"\(l.end.x)\" y2=\"\(l.end.y)\">\n"
        for (stop, ink) in zip(l.stops, l.colors) {
            defs += "      <stop offset=\"\(stop)\" stop-color=\"\(String(format: "#%06X", ink))\"/>\n"
        }
        defs += "    </linearGradient>\n"
        paths += "  <path d=\"\(l.shape.svg) Z\" fill=\"url(#\(l.name))\"/>\n"
    }
    let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1254 1254\">\n  <defs>\n\(defs)  </defs>\n\(paths)</svg>\n"
    try svg.write(toFile: "docs/reference/oneday-mark.svg", atomically: true, encoding: .utf8)
}

private func catalog(_ url: URL, images: [[String: Any]]) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1] as [String: Any]]
    try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        .write(to: url.appendingPathComponent("Contents.json"))
}

@main
enum GenerateAppIcons {
    static func main() throws {
        let url = assets.appendingPathComponent("AppIcon.appiconset/icon-1024.png")
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let master = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(master.width == 1024 && master.height == 1024)
        for theme in ChatThemes.all {
            try autoreleasepool {
                let primary = theme.id == "messageBlue"
                let suffix = theme.id.prefix(1).uppercased() + theme.id.dropFirst()
                let icons = assets.appendingPathComponent(primary ? "AppIcon.appiconset" : "AppIcon-\(suffix).appiconset")
                let thumbs = assets.appendingPathComponent("IconThumb-\(primary ? "Default" : suffix).imageset")
                let modes = primary ? ["", "dark", "tinted"] : ["", "dark"]
                func entries(_ preview: Bool) -> [[String: Any]] {
                    modes.filter { !preview || $0 != "tinted" }.map { mode in
                        let name = preview ? "thumb-504" : "icon-1024"
                        var entry: [String: Any] = [
                            "filename": name + (mode.isEmpty ? "" : "-" + mode) + ".png",
                            "idiom": "universal"
                        ]
                        // A scale on a single-size iOS app icon makes actool skip the device PNGs.
                        if preview {
                            entry["scale"] = "3x"
                        } else {
                            entry["size"] = "1024x1024"
                            entry["platform"] = "ios"
                        }
                        if !mode.isEmpty { entry["appearances"] = [["appearance": "luminosity", "value": mode]] }
                        return entry
                    }
                }
                try catalog(icons, images: entries(false))
                try catalog(thumbs, images: entries(true))
                let day = primary ? master : render(.theme(theme, dark: false))
                let night = render(.theme(theme, dark: true))
                if primary {
                    export(render(.tinted), to: icons.appendingPathComponent("icon-1024-tinted.png"))
                    for size in [60, 120, 180] {
                        export(master, to: assets.appendingPathComponent("BrandOneDay.imageset/oneday-\(size).png"), size: size)
                    }
                } else {
                    export(day, to: icons.appendingPathComponent("icon-1024.png"))
                }
                export(night, to: icons.appendingPathComponent("icon-1024-dark.png"))
                export(day, to: thumbs.appendingPathComponent("thumb-504.png"), size: 504)
                export(night, to: thumbs.appendingPathComponent("thumb-504-dark.png"), size: 504)
                print(theme.id, theme.displayName)
            }
        }
        try writeSVG()
    }
}
