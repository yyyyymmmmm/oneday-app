import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import CoreImage

/// The original feather colors and the neutral ink of the face are separate.
/// Use the icon palette for colored themes without tinting photos or eyes.
struct TiantianInk: Equatable, Hashable, Sendable {
    let color: UInt32?

    init(theme: ChatTheme, dark: Bool) {
        switch theme.id {
        case ChatThemes.defaultID, "messageBlue": color = nil
        default: color = dark ? theme.brandInks.light : theme.brandInks.base
        }
    }

    func shade(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        guard let color else { return rgb }
        let blue = rgb.z
        let chroma = blue - rgb.x
        // Leave the bright white face, warm bill, feet and deep navy eye shadows alone.
        let weight = min(1, max(0, (chroma - 0.09) * 5)) * min(1, max(0, (blue - 0.27) * 4))
        guard weight > 0 else { return rgb }
        let ink = SIMD3<Float>(Float(color >> 16), Float((color >> 8) & 255), Float(color & 255)) / 255
        let light = min(1, max(0, (rgb.y - 0.40) * 1.46))
        let shadow = max(0.15, min(1, (rgb.y + rgb.x * 0.5) * 1.7))
        let base = ink * (0.48 + 0.52 * shadow)
        let feather = base + (SIMD3<Float>(repeating: 1) - base) * light
        return rgb + (feather - rgb) * (weight * 0.94)
    }
}

/// Two matched poses. Render once per palette off the main thread. Neither the
/// blink nor the floating motion runs a filter or decodes a frame every tick.
actor TiantianFrames {
    struct Pair: Sendable {
        let ink: TiantianInk
        let open: UIImage
        let closed: UIImage
    }

    static let shared = TiantianFrames()
    private var recent: [Pair] = []
    private var atlasInk: TiantianInk?
    private var atlases: [TiantianAction: UIImage] = [:]
    private lazy var context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func frames(_ ink: TiantianInk) -> Pair? {
        if let pair = recent.first(where: { $0.ink == ink }) { return pair }
        guard let source = UIImage(named: AgentAvatarPreset.tiantian.assetName),
              let blink = UIImage(named: "TiantianBlink") else { return nil }
        func prepare(_ image: UIImage) -> UIImage {
            let preview = image.preparingThumbnail(of: CGSize(width: 512, height: 512)) ?? image
            return render(preview, ink: ink)
        }
        let pair = Pair(ink: ink, open: prepare(source), closed: prepare(blink))
        if recent.count >= 3 { recent.removeFirst() }
        recent.append(pair)
        return pair
    }

    func atlas(_ action: TiantianAction, ink: TiantianInk) -> UIImage? {
        if atlasInk != ink {
            atlasInk = ink
            atlases.removeAll()
        }
        if let image = atlases[action] { return image }
        guard let source = UIImage(named: action.rawValue) else { return nil }
        let image = render(source, ink: ink)
        atlases[action] = image
        return image
    }

    private func render(_ image: UIImage, ink: TiantianInk) -> UIImage {
        guard ink.color != nil else { return image }
        let side = 24
        var cube = [Float]()
        cube.reserveCapacity(side * side * side * 4)
        for b in 0..<side {
            for g in 0..<side {
                for r in 0..<side {
                    let rgb = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(side - 1)
                    let output = ink.shade(rgb)
                    cube.append(contentsOf: [output.x, output.y, output.z, 1])
                }
            }
        }
        let data = cube.withUnsafeBytes { Data($0) }
        guard !data.isEmpty, let cg = image.cgImage else { return image }
        let filtered = CIImage(cgImage: cg).applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": side, "inputCubeData": data
        ])
        guard let result = context.createCGImage(filtered, from: filtered.extent) else { return image }
        return UIImage(cgImage: result, scale: image.scale, orientation: .up)
    }
}

struct TiantianAvatar: View {
    let diameter: CGFloat
    let motion: BotAvatarMotionState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarStaticFrame) private var staticFrame
    @AppStorage(AppearanceStorageKeys.chatTheme) private var themeID: String?
    @State private var frames: TiantianFrames.Pair?
    @State private var blink = false
    @Environment(\.tiantianReplay) private var replay
    @State private var playback: (TiantianAction, UIImage)?
    @State private var turnRequest = 0
    @State private var previousReplay = 0

    private struct Cue: Equatable {
        let live: Bool
        let ink: TiantianInk
        let motion: BotAvatarMotionState
        let replay: Int
    }

    private var ink: TiantianInk {
        TiantianInk(theme: ChatThemes.theme(forID: themeID), dark: scheme == .dark)
    }

    private var live: Bool { scene == .active && !reduceMotion && !staticFrame }

    private var movement: (rise: CGFloat, tilt: Double, halfCycle: Double) {
        switch motion {
        case .idle:       (0.019, 1.5, 1.90)
        case .connecting: (0.027, 3.5, 0.86)
        case .working:    (0.032, 2.2, 0.76)
        case .creating:   (0.029, 4.0, 1.05)
        case .waiting:    (0.010, 5.0, 2.15)
        case .milestone:  (0.050, 5.0, 0.56)
        }
    }

    var body: some View {
        Group {
            if live {
                pose.phaseAnimator([false, true]) { image, up in
                    image
                        .rotationEffect(.degrees(up ? movement.tilt : -movement.tilt * 0.42))
                        .offset(y: diameter * movement.rise * (up ? -1 : 1))
                } animation: { _ in .easeInOut(duration: movement.halfCycle) }
            } else {
                face
            }
        }
        .frame(width: diameter, height: diameter)
        .task(id: ink) {
            let result = await TiantianFrames.shared.frames(ink)
            if !Task.isCancelled { frames = result }
        }
        .onChange(of: replay) { _, _ in
            // A newly mounted header must not replay an earlier reply.
            if live { turnRequest &+= 1 }
        }
        .task(id: Cue(live: live, ink: ink, motion: motion, replay: turnRequest)) {
            playback = nil
            guard live else { return }
            let requested = turnRequest != previousReplay
            previousReplay = turnRequest
            do {
                if requested || motion == .milestone {
                    try await play(.turn)
                }
                if motion == .connecting {
                    try await play(.fly, repeatContinuously: true)
                } else {
                    let active = motion == .working || motion == .creating
                    if !active { try await Task.sleep(for: .seconds(6)) }
                    while !Task.isCancelled {
                        try await play(.fly, beats: active ? 2 : 1)
                        try await Task.sleep(for: .seconds(active ? 3 : 11))
                    }
                }
            } catch { return }
        }
        .task(id: live) {
            blink = false
            guard live else { return }
            do {
                try await Task.sleep(for: .milliseconds(1450))
                while !Task.isCancelled {
                    blink = true
                    try await Task.sleep(for: .milliseconds(135))
                    blink = false
                    try await Task.sleep(for: .milliseconds(Int.random(in: 2950...5650)))
                }
            } catch { blink = false }
        }
    }

    private func play(_ action: TiantianAction, beats: Int = 1, repeatContinuously: Bool = false) async throws {
        guard let image = await TiantianFrames.shared.atlas(action, ink: ink) else { return }
        try Task.checkCancellation()
        playback = (action, image)
        if repeatContinuously { return }
        try await Task.sleep(for: .seconds(action.duration * Double(beats)))
        playback = nil
    }

    @ViewBuilder
    private var pose: some View {
        if let (action, image) = playback {
            TiantianSequence(image: image, action: action)
                .id(action)
                .frame(width: diameter, height: diameter)
                .scaleEffect(1600.0 / 1254.0)
        } else {
            face
        }
    }

    private var face: some View {
        let open = frames.map { Image(uiImage: $0.open) } ?? Image(AgentAvatarPreset.tiantian.assetName)
        return open.resizable().interpolation(.high).scaledToFit()
            .overlay {
                // Only substitute the two eyelids. Keep the silhouette, crest and
                // feather highlights stable even at the largest preview size.
                if let frames, live && blink {
                    Image(uiImage: frames.closed).resizable().scaledToFit()
                        .mask {
                            ZStack {
                                eye(x: 0.418, y: 0.477)
                                eye(x: 0.683, y: 0.412)
                            }
                        }
                        .transition(.opacity)
                }
            }
            .animation(live ? .easeOut(duration: 0.045) : nil, value: blink)
    }

    private func eye(x: CGFloat, y: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [.white, .white, .clear], center: .center,
                                 startRadius: diameter * 0.05, endRadius: diameter * 0.092))
            .frame(width: diameter * 0.19, height: diameter * 0.19)
            .position(x: diameter * x, y: diameter * y)
    }
}

/// Use the product of a 3D rig rather than rotating a flat profile in the UI.
/// The atlas is uploaded once and Core Animation advances its sampling rect.
enum TiantianAction: String, Sendable {
    case fly = "TiantianFlight"
    case turn = "TiantianSpin"
    var rows: Int { self == .turn ? 5 : 4 }
    var duration: Double { self == .turn ? 1.08 : 0.63 }
    var columns: Int { 6 }

    func rect(_ index: Int) -> CGRect {
        let w = 1 / CGFloat(columns), h = 1 / CGFloat(rows)
        return CGRect(x: CGFloat(index % columns) * w, y: CGFloat(index / columns) * h, width: w, height: h)
    }
}

extension EnvironmentValues {
    @Entry var tiantianReplay = 0
}

private struct TiantianSequence: UIViewRepresentable {
    let image: UIImage
    let action: TiantianAction

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.contents = image.cgImage
        view.layer.contentsGravity = .resize
        view.layer.contentsRect = action.rect(0)
        let playback = CAKeyframeAnimation(keyPath: "contentsRect")
        let frames = action.columns * action.rows
        playback.values = (0...frames).map { NSValue(cgRect: action.rect($0 % frames)) }
        playback.calculationMode = .discrete
        playback.duration = action.duration
        playback.repeatCount = .infinity
        view.layer.add(playback, forKey: "tiantian.pose")
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        // The sequence is recreated when the action changes. A new theme
        // replaces its texture without restarting the playback clock.
        view.layer.contents = image.cgImage
    }
}

/// Only dedicated preview surfaces respond to taps. The chat avatar continues
/// to navigate to the hub and never intercepts that gesture to play a trick.
struct TiantianPreviewButton<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replay = 0
    let enabled: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        if enabled && !reduceMotion {
            Button {
                Haptics.selection()
                replay &+= 1
            } label: {
                content().environment(\.tiantianReplay, replay)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("让天天转一圈"))
        } else {
            content().accessibilityHidden(true)
        }
    }
}
