import OneDayCore
import OneDayDesign
import SwiftUI

// Stringers E12 · Send Micro Flight — 手动发送分支。
// https://stringers.io/motion/code/swiftui/send-paper-plane-micro-flight.swift
enum SendFlightPalette {
    static let sent = Color(hex: 0x34D399)
    static let idlePlate = Color(hex: 0x222838)
    static let cobalt = Color(hex: 0x2E5BFF)
    static let skyTick = Color(hex: 0x8FA9FF)
}

enum SendFlightStage: Equatable {
    case ready, flying, sent
}

enum SendFlightMotion {
    static let press = Animation.interactiveSpring(response: 0.22, dampingFraction: 0.7)
    static let chargeRelease = Animation.spring(response: 0.3, dampingFraction: 0.55)
    static let flightDuration = 0.72
    static let flight = Animation.timingCurve(0.32, 0.04, 0.24, 1, duration: flightDuration)
    static let bubbleDelay = 0.07
    static let bubble = Animation.spring(response: 0.44, dampingFraction: 0.7)
    static let sentDelay = bubbleDelay + 0.25
    // 回执最小滞留 0.68s→0.30s（2026-12-12 发送
    // 慢专题⑤观感税削减）：旧值 sentDelay+0.36
    // 让每条消息「发送中」至少挂 ~0.7 秒；0.30 与
    // sent 舞台（sentDelay=0.32 对勾亮起）基本同
    // 拍，纸飞机飞行（flightDuration 0.72）与对
    // 勾动画全程不变，只是不再等动画走完才翻
    // 「已送达」
    static let receiptDelay = 0.30
    static let receipt = Animation.easeOut(duration: 0.34)
    static let sent = Animation.spring(response: 0.34, dampingFraction: 0.56)
    // released(): performSend 的最后 0.36 秒，加手动发送后停留的 2.6 秒。
    static let sentHold = 2.6
    static let dockDelay = receiptDelay + sentHold
    static let receiptHold = sentHold + 0.6
    static let fadeDuration = 0.42
    static let dock = Animation.spring(response: 0.4, dampingFraction: 0.64)
    static let plate = Animation.easeOut(duration: 0.24)
}

enum SendFlightGeometry {
    static let control = CGPoint(x: 40, y: -46)
    static let end = CGPoint(x: 52, y: -158)

    static func point(_ t: CGFloat) -> CGPoint {
        let a = 2 * (1 - t) * t
        let b = t * t
        return CGPoint(
            x: a * control.x + b * end.x,
            y: a * control.y + b * end.y
        )
    }

    static func heading(_ t: CGFloat) -> CGFloat {
        let dx = 2 * (1 - t) * control.x + 2 * t * (end.x - control.x)
        let dy = 2 * (1 - t) * control.y + 2 * t * (end.y - control.y)
        return atan2(dy, dx)
    }
}

@MainActor
@Observable
final class SendFlightDirector {
    private(set) var stage: SendFlightStage = .ready
    private(set) var flight: CGFloat = 0
    private(set) var finishedFlying = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var receiptTask: Task<Void, Never>?

    private(set) var latestMessage: SendFlightMessage?

    var confirmedMessage: SendFlightMessage? {
        guard let message = latestMessage,
              message.entry.sendState == .accepted || message.entry.sendState == .delivered
        else { return nil }
        return message
    }

    func startReceiptIfConfirmed(reduceMotion: Bool) {
        guard receiptTask == nil, let message = confirmedMessage else { return }
        receiptTask = Task { [weak self] in
            await self?.finishReceipt(message, reduceMotion: reduceMotion)
        }
    }

    // Owned by the conversation, so recycling a cell cannot restart the receipt clock.
    func finishReceipt(_ message: SendFlightMessage, reduceMotion: Bool) async {
        guard latestMessage === message, confirmedMessage === message else { return }
        let earliest = message.launchTime.advanced(by: .seconds(reduceMotion ? 0 : SendFlightMotion.receiptDelay))
        let start = message.receiptTime ?? max(earliest, .now)
        message.receiptTime = start
        let fade = start.advanced(by: .seconds(SendFlightMotion.receiptHold))
        do {
            try await Task.sleep(until: start, clock: .continuous)
            guard latestMessage === message else { return }
            withAnimation(reduceMotion ? nil : SendFlightMotion.receipt) { message.showedReceipt = true }
            try await Task.sleep(until: fade, clock: .continuous)
            guard latestMessage === message else { return }
            if !reduceMotion {
                withAnimation(.easeInOut(duration: SendFlightMotion.fadeDuration)) { message.fading = true }
                try await Task.sleep(until: fade.advanced(by: .seconds(SendFlightMotion.fadeDuration)), clock: .continuous)
            }
            if latestMessage === message {
                message.receiptFinished = true
                latestMessage = nil
                receiptTask = nil
            }
        } catch { /* A new send or a change of conversation cancelled this receipt. */ }
    }

    func leaveConversation() {
        reset()
        cancelReceipt()
        latestMessage = nil
    }

    func launch(entry: ChatEntry, reduceMotion: Bool) {
        reset()
        cancelReceipt()
        latestMessage = SendFlightMessage(entry: entry)
        guard !reduceMotion else { return }
        withTransaction(Transaction(animation: nil)) { stage = .flying }
        withAnimation(SendFlightMotion.flight) { flight = 1 }

        task = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(SendFlightMotion.sentDelay))
                withAnimation(SendFlightMotion.sent) { stage = .sent }
                try await Task.sleep(for: .seconds(SendFlightMotion.flightDuration - SendFlightMotion.sentDelay))
                finishedFlying = true
                try await Task.sleep(for: .seconds(SendFlightMotion.dockDelay - SendFlightMotion.flightDuration))
                withTransaction(Transaction(animation: nil)) { flight = 0 }
                withAnimation(SendFlightMotion.dock) { stage = .ready }
                task = nil
            } catch { /* A new press or a departing composer cancelled this flight. */ }
        }
    }

    private func cancelReceipt() {
        receiptTask?.cancel()
        receiptTask = nil
    }

    func reset() {
        task?.cancel()
        task = nil
        withTransaction(Transaction(animation: nil)) {
            stage = .ready
            flight = 0
            finishedFlying = false
        }
    }
}

struct SendPaperPlaneGlyph: View {
    let stage: SendFlightStage
    let charge: CGFloat
    let flight: CGFloat
    let armed: Bool

    private var isReady: Bool { stage == .ready }
    private var isSent: Bool { stage == .sent }

    var body: some View {
        ZStack {
            plate
            SendLaunchRipple(progress: flight)
                .animation(flight == 0 ? nil : SendFlightMotion.flight, value: flight)
            SendFlightTrail(progress: flight)
                .animation(flight == 0 ? nil : SendFlightMotion.flight, value: flight)
            restingPlane
            flyingPlane
                .animation(flight == 0 ? nil : SendFlightMotion.flight, value: flight)
            checkMark
        }
        // ChatBottomBarView 清除父事务以固定输入行；在字形内部恢复各相位的动画。
        .animation(isSent ? SendFlightMotion.sent : (isReady ? SendFlightMotion.dock : nil), value: stage)
        .animation(charge == 0 ? SendFlightMotion.chargeRelease : SendFlightMotion.press, value: charge)
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var plate: some View {
        let lit = isReady && armed
        return ZStack {
            Circle().fill(SendFlightPalette.idlePlate)
            Circle().fill(DesignTokens.sendActionFill).opacity(lit ? 1 : 0)
            Circle().fill(SendFlightPalette.sent.opacity(0.16)).opacity(isSent ? 1 : 0)
            Circle().strokeBorder(
                isSent ? SendFlightPalette.sent.opacity(0.55) : Color.white.opacity(0.1),
                lineWidth: 0.75
            )
        }
        .shadow(color: SendFlightPalette.cobalt.opacity(lit ? 0.5 : 0), radius: 9, x: 0, y: 3)
        .scaleEffect(1 - 0.06 * charge)
        .animation(SendFlightMotion.plate, value: stage)
        .animation(SendFlightMotion.plate, value: armed)
    }

    private var restingPlane: some View {
        Image(systemName: "paperplane.fill")
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(armed ? DesignTokens.sendActionText : Color(hex: 0x6F7890))
            .rotationEffect(.degrees(isReady ? Double(-4 * charge) : -18))
            .scaleEffect(isReady ? 1 - 0.1 * charge : 0.4)
            .offset(
                x: isReady ? -1 - 3.4 * charge : -11,
                y: isReady ? 1 + 3.4 * charge : 11
            )
            .opacity(isReady ? 1 : 0)
    }

    private var flyingPlane: some View {
        Image(systemName: "paperplane.fill")
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(DesignTokens.sendActionText)
            .shadow(color: SendFlightPalette.cobalt.opacity(0.9), radius: 6, x: 0, y: 0)
            .offset(x: -1, y: 1)
            .modifier(SendPlaneFlight(progress: flight))
            .allowsHitTesting(false)
    }

    private var checkMark: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 14, weight: .heavy))
            .foregroundStyle(SendFlightPalette.sent)
            .scaleEffect(isSent ? 1 : 0.2)
            .rotationEffect(.degrees(isSent ? 0 : -30))
            .opacity(isSent ? 1 : 0)
    }
}

// MARK: - 飞行 Animatable（参考 PlaneFlight / FlightTrail / LaunchRipple，逐值照抄）

struct SendPlaneFlight: ViewModifier, Animatable {
    nonisolated var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let point = SendFlightGeometry.point(p)
        let turn = SendFlightGeometry.heading(p) + .pi / 4
        let lift = 1 + 0.2 * sin(p * .pi) - 0.38 * p
        let fade: CGFloat = p <= 0.001 ? 0 : (p < 0.6 ? 1 : max(0, 1 - (p - 0.6) / 0.4))
        return content
            .rotationEffect(.radians(Double(turn)))
            .scaleEffect(lift)
            .offset(x: point.x, y: point.y)
            .opacity(Double(fade))
    }
}

private struct SendTrailShape: Shape {
    func path(in rect: CGRect) -> Path {
        let origin = CGPoint(x: rect.midX, y: rect.midY)
        let control = SendFlightGeometry.control
        let end = SendFlightGeometry.end
        var path = Path()
        path.move(to: origin)
        path.addQuadCurve(
            to: CGPoint(x: origin.x + end.x, y: origin.y + end.y),
            control: CGPoint(x: origin.x + control.x, y: origin.y + control.y)
        )
        return path
    }
}

struct SendFlightTrail: View, Animatable {
    nonisolated var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let head = max(0, p - 0.07)
        let tail = max(0, p - 0.46)
        let alpha: CGFloat = p <= 0.001 ? 0 : min(1, (1 - p) * 2.4)
        return SendTrailShape()
            .trim(from: tail, to: head)
            .stroke(
                SendFlightPalette.skyTick.opacity(0.75),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1.5, 5])
            )
            .opacity(Double(alpha))
            .allowsHitTesting(false)
    }
}

struct SendLaunchRipple: View, Animatable {
    nonisolated var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let alpha: CGFloat = p <= 0.001 ? 0 : (1 - p) * 0.55
        return Circle()
            .stroke(SendFlightPalette.skyTick, lineWidth: 1.2)
            .scaleEffect(1 + 0.85 * p)
            .opacity(Double(alpha))
            .allowsHitTesting(false)
    }
}

// 只给本次新发的消息保留回执；cell 重配后沿用同一起飞时刻。
@Observable
final class SendFlightMessage: Identifiable {
    static let receiptHeight: CGFloat = 14
    static let spacing: CGFloat = 4

    let entry: ChatEntry
    var id: UUID { entry.id }
    let launchTime = ContinuousClock.now
    var arrived = false
    var showedReceipt = false

    var receiptTime: ContinuousClock.Instant?
    var fading = false
    var receiptFinished = false

    init(entry: ChatEntry) { self.entry = entry }

    /// 本次起飞已持续秒数：共用呈现判定非投递
    /// 相位（排队/上传/等待连接）的宽限起算点，
    /// 不按条目 createdAt（旧条目重发不零宽限）
    var launchElapsedSeconds: TimeInterval {
        let d = launchTime.duration(to: .now)
        return TimeInterval(d.components.seconds)
            + TimeInterval(d.components.attoseconds) / 1e18
    }
}

struct SendFlightBubble<Content: View>: View {
    let message: SendFlightMessage
    let confirmed: Bool
    /// 共用呈现判定文案（2026-12-12 362 复
    /// 查）：排队中/上传中/等待连接/发送中由
    /// SendingLabelPolicy 单口径派生后传入，本
    /// 面不再自判——旧口径未确认满宽限一律报
    /// 「发送中」，排队/停泊/上传/首轮思考全程
    /// 误报。nil＝宽限内或已受理/生成中，只留
    /// 空位或翻已送达
    let presentationLabel: String?
    /// 宽限到期唤醒父面重算呈现（排队/上传相位
    /// 无泵武装，靠本面到点敲 epoch）
    var onPresentationWake: () -> Void = {}
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let arrived = reduceMotion || message.arrived
        let delivered = confirmed && message.showedReceipt
        VStack(alignment: .trailing, spacing: SendFlightMessage.spacing) {
            content
            if !message.receiptFinished {
                receipt(delivered: delivered)
            }
        }
        .scaleEffect(arrived ? 1 : 0.55, anchor: .bottomTrailing)
        .offset(y: arrived ? 0 : 26)
        .opacity(arrived ? 1 : 0)
        .task {
            guard !message.arrived else { return }
            let start = message.launchTime.advanced(by: .seconds(SendFlightMotion.bubbleDelay))
            if !reduceMotion {
                try? await Task.sleep(until: start, clock: .continuous)
            }
            guard !Task.isCancelled else { return }
            let animate = !reduceMotion && ContinuousClock.now < start.advanced(by: .seconds(0.44))
            withAnimation(animate ? SendFlightMotion.bubble : nil) { message.arrived = true }
        }
        .task {
            let wake = message.launchTime.advanced(
                by: .seconds(SendingLabelPolicy.wakeSeconds))
            try? await Task.sleep(until: wake, clock: .continuous)
            guard !Task.isCancelled else { return }
            onPresentationWake()
        }
    }

    private func receipt(delivered: Bool) -> some View {
        HStack(spacing: 4) {
            if !delivered, let presentationLabel {
                Text(presentationLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(DesignTokens.pageHint)
            }
            // The animated check remains the visual receipt. VoiceOver gets
            // the spoken equivalent without an additional visible label.
            SendFlightDoubleCheck()
                .trim(from: 0, to: delivered ? 1 : 0)
                .stroke(DesignTokens.accent, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 13, height: 7.5)
        }
        .padding(.trailing, 2)
        .frame(height: SendFlightMessage.receiptHeight)
        .accessibilityElement(children: .ignore)
        .opacity(message.fading ? 0 : 1)
        .accessibilityHidden(message.fading || (!delivered && presentationLabel == nil))
        .accessibilityLabel(
            delivered ? "已送达" : (presentationLabel ?? ""))
        .accessibilityIdentifier("chat.deliveryReceipt")
    }
}

private struct SendFlightDoubleCheck: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + 0.55 * h))
        path.addLine(to: CGPoint(x: rect.minX + 0.25 * w, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + 0.68 * w, y: rect.minY + 0.05 * h))
        path.move(to: CGPoint(x: rect.minX + 0.38 * w, y: rect.minY + 0.74 * h))
        path.addLine(to: CGPoint(x: rect.minX + 0.57 * w, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 0.05 * h))
        return path
    }
}
