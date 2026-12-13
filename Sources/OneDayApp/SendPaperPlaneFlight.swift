import OneDayCore
import OneDayDesign
import SwiftUI

// Stringers E12 · Send Micro Flight — 手动发送分支。
// https://stringers.io/motion/code/swiftui/send-paper-plane-micro-flight.swift
enum SendFlightPalette {
    static let idlePlate = Color(hex: 0x222838)
    static let cobalt = Color(hex: 0x2E5BFF)
    static let skyTick = Color(hex: 0x8FA9FF)
}

enum SendFlightStage: Equatable {
    case ready, flying
}

enum SendFlightMotion {
    static let press = Animation.interactiveSpring(response: 0.22, dampingFraction: 0.7)
    static let chargeRelease = Animation.spring(response: 0.3, dampingFraction: 0.55)
    static let flightDuration = 0.72
    static let flight = Animation.timingCurve(0.32, 0.04, 0.24, 1, duration: flightDuration)
    static let clearDraft = Animation.easeOut(duration: 0.2)
    static let bubbleDelay = 0.07
    static let bubble = Animation.spring(response: 0.44, dampingFraction: 0.7)
    static let receiptDelay = bubbleDelay + 0.25 + 0.36
    static let afterConfirmation = 0.36
    static let receipt = Animation.easeOut(duration: 0.34)
    static let receiptHold = 2.6 + 0.6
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
    @ObservationIgnored private var flightTask: Task<Void, Never>?
    @ObservationIgnored private var buttonOwner: SendFlightMessage?
    private(set) var latestMessage: SendFlightMessage?
    private(set) var messages: [UUID: SendFlightMessage] = [:]

    // A retry can reuse a row. Observe the attempt as well as every delivery transition,
    // including pending → failed (both have no confirmation).
    struct Delivery: Equatable {
        let attempt: UUID
        let state: ChatSendState?
        let failed: Bool
    }

    var deliveries: [UUID: Delivery] {
        messages.mapValues { message in
            let failed = message.failed
            return Delivery(attempt: message.attempt, state: failed ? nil : message.entry.sendState,
                            failed: failed)
        }
    }

    var confirmedMessage: SendFlightMessage? {
        guard let message = latestMessage, message.confirmed else { return nil }
        return message
    }

    func startReceiptIfConfirmed(reduceMotion: Bool) {
        for message in Array(messages.values) {
            if message.failed {
                remove(message)
                continue
            }
            guard message.confirmed else {
                if message.receiptTask != nil {
                    message.cancelReceipt()
                    if buttonOwner === message { reset() }
                }
                continue
            }
            guard message.receiptTask == nil else { continue }
            message.receiptTask = Task { @MainActor [weak self, weak message] in
                guard let self, let message, !Task.isCancelled else { return }
                await self.finishReceipt(message, reduceMotion: reduceMotion || message.reduced)
            }
        }
    }

    // 回执只属于消息。迟到的确认推迟气泡双勾，不改变输入框状态。
    func finishReceipt(_ message: SendFlightMessage, reduceMotion: Bool) async {
        func ownsReceipt() -> Bool {
            !Task.isCancelled && messages[message.id] === message && message.confirmed
        }
        guard ownsReceipt() else { return }
        let now = ContinuousClock.now
        let delivered = reduceMotion ? now : max(
            message.launchTime.advanced(by: .seconds(SendFlightMotion.receiptDelay)),
            now.advanced(by: .seconds(SendFlightMotion.afterConfirmation))
        )
        message.receiptTime = delivered
        let fade = delivered.advanced(by: .seconds(SendFlightMotion.receiptHold))
        do {
            try await Task.sleep(until: delivered, clock: .continuous)
            guard ownsReceipt() else { return }
            withAnimation(reduceMotion ? nil : SendFlightMotion.receipt) { message.showedReceipt = true }
            try await Task.sleep(until: fade, clock: .continuous)
            guard ownsReceipt() else { return }
            if !reduceMotion {
                withAnimation(.easeInOut(duration: SendFlightMotion.fadeDuration)) { message.fading = true }
                try await Task.sleep(until: fade.advanced(by: .seconds(SendFlightMotion.fadeDuration)), clock: .continuous)
            }
            guard ownsReceipt() else { return }
            message.receiptFinished = true
            message.receiptTask = nil
            messages[message.id] = nil
            if latestMessage === message { latestMessage = nil }
        } catch { /* The owning attempt was discarded. */ }
    }

    private func remove(_ message: SendFlightMessage) {
        guard messages[message.id] === message else { return }
        if buttonOwner === message { reset() }
        message.cancelReceipt()
        messages[message.id] = nil
        if latestMessage === message { latestMessage = nil }
    }

    func leaveConversation() {
        reset()
        for message in messages.values { message.cancelReceipt() }
        messages.removeAll()
        latestMessage = nil
    }

    func launch(entry: ChatEntry, reduceMotion: Bool) {
        reset()
        if let previous = messages[entry.id] { remove(previous) }
        let message = SendFlightMessage(entry: entry, reduced: reduceMotion)
        latestMessage = message
        messages[entry.id] = message
        guard !reduceMotion else { return }
        buttonOwner = message
        withTransaction(Transaction(animation: nil)) { stage = .flying }
        withAnimation(SendFlightMotion.flight) { flight = 1 }
        flightTask = Task { @MainActor [weak self, weak message] in
            guard let message else { return }
            let end = message.launchTime.advanced(by: .seconds(SendFlightMotion.flightDuration))
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard let self, self.buttonOwner === message, !Task.isCancelled else { return }
            self.buttonOwner = nil
            withTransaction(Transaction(animation: nil)) { self.flight = 0 }
            withAnimation(SendFlightMotion.dock) { self.stage = .ready }
            self.flightTask = nil
        }
    }

    // Typing again releases the button only. Earlier bubbles own their independent receipts.
    func reset() {
        flightTask?.cancel()
        flightTask = nil
        buttonOwner = nil
        withTransaction(Transaction(animation: nil)) {
            stage = .ready
            flight = 0
        }
    }
}

struct SendPaperPlaneGlyph: View {
    let stage: SendFlightStage
    let charge: CGFloat
    let flight: CGFloat
    let armed: Bool
    private var isReady: Bool { stage == .ready }

    var body: some View {
        ZStack {
            ZStack {
                plate
                restingPlane
            }
            .opacity(armed ? 1 : 0)
            SendLaunchRipple(progress: flight)
                .animation(flight == 0 ? nil : SendFlightMotion.flight, value: flight)
            SendFlightTrail(progress: flight)
                .animation(flight == 0 ? nil : SendFlightMotion.flight, value: flight)
            flyingPlane
                .animation(flight == 0 ? nil : SendFlightMotion.flight, value: flight)
        }
        // ChatBottomBarView 清除父事务以固定输入行；在字形内部恢复各相位的动画。
        .animation(isReady ? SendFlightMotion.dock : nil, value: stage)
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
            Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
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

    let entry: ChatEntry
    let id: UUID
    let attempt = UUID()
    let reduced: Bool
    @ObservationIgnored var receiptTask: Task<Void, Never>?
    private let persistedAtLaunch: Bool
    var failed: Bool {
        entry.isDeleted || (persistedAtLaunch && entry.modelContext == nil)
            || entry.sendFailed || entry.sendState == .failed
    }
    var confirmed: Bool { !failed && (entry.sendState == .accepted || entry.sendState == .delivered) }
    let launchTime = ContinuousClock.now
    @ObservationIgnored var didWakePresentation = false
    var arrived = false
    var showedReceipt = false

    var receiptTime: ContinuousClock.Instant?
    var fading = false
    var receiptFinished = false

    init(entry: ChatEntry, reduced: Bool = false) {
        self.entry = entry
        id = entry.id
        persistedAtLaunch = entry.modelContext != nil
        self.reduced = reduced
    }

    func cancelReceipt() {
        receiptTask?.cancel()
        receiptTask = nil
        receiptTime = nil
        showedReceipt = false
        fading = false
    }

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
    let message: SendFlightMessage?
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
        let arrived = reduceMotion || message == nil || message?.reduced == true || message?.arrived == true
        // Keep the bubble as the sole layout child. Receipts never reserve or relinquish height.
        content
            .overlay(alignment: .bottomTrailing) {
                if let message, !message.receiptFinished {
                    receipt(message, delivered: message.showedReceipt && message.confirmed)
                        .offset(x: 9, y: -1)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(arrived ? 1 : 0.55, anchor: .bottomTrailing)
            .offset(y: arrived ? 0 : 26)
            .opacity(arrived ? 1 : 0)
            .task(id: message?.attempt) {
                guard let message, !message.arrived, !message.reduced else { return }
                let start = message.launchTime.advanced(by: .seconds(SendFlightMotion.bubbleDelay))
                if !reduceMotion {
                    try? await Task.sleep(until: start, clock: .continuous)
                }
                guard !Task.isCancelled else { return }
                let animate = !reduceMotion && ContinuousClock.now < start.advanced(by: .seconds(0.44))
                withAnimation(animate ? SendFlightMotion.bubble : nil) { message.arrived = true }
            }
            .task(id: message?.attempt) {
                guard let message, !message.didWakePresentation, !message.confirmed else { return }
                let wake = message.launchTime.advanced(
                    by: .seconds(SendingLabelPolicy.wakeSeconds))
                try? await Task.sleep(until: wake, clock: .continuous)
                guard !Task.isCancelled, !message.didWakePresentation,
                      !message.failed, !message.confirmed else { return }
                message.didWakePresentation = true
                onPresentationWake()
            }
    }

    private func receipt(_ message: SendFlightMessage, delivered: Bool) -> some View {
        // Inside the 16 pt outer gutter, with only the bubble's rounded edge behind the badge.
        // Pending status keeps its spoken description and uses the same footprint as success.
        ZStack {
            if !delivered, presentationLabel != nil {
                Image(systemName: "clock")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DesignTokens.pageHint)
            }
            SendFlightDoubleCheck()
                .trim(from: 0, to: delivered ? 1 : 0)
                .stroke(DesignTokens.accent, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 13, height: 7.5)
        }
        .frame(width: 18, height: 13)
        .background(DesignTokens.pageBackground, in: Capsule())
        .accessibilityElement(children: .ignore)
        .scaleEffect(message.fading ? 0.92 : 1, anchor: .trailing)
        .opacity(message.fading || (!delivered && presentationLabel == nil) ? 0 : 1)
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
