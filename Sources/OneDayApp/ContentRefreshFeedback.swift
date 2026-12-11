import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

@MainActor @Observable
final class ContentRefreshFeedback {
    enum Phase: Equatable {
        case requesting, reading, finished(Int), failed(String)
    }
    private(set) var phase: Phase?
    private(set) var token = UUID()
    /// 本轮进行态起始时刻（begin/转 reading 时记）：
    /// begin 自愈判陈旧用，见 staleInProgressLimit
    private var phaseStartedAt: Date?

    /// 进行态陈旧上限：生成等待上限 30 秒＋重拉读数
    /// 余量（waitUntilSettled 硬上限 32 秒同族）。超
    /// 此仍停在 requesting/reading＝本轮所有者已早
    /// 退/身亡（切账号 guard return 曾把相位永久卡
    /// 死、begin 恒 nil 再也刷不动——状态残留实锤
    /// 三），begin 见陈旧进行态直接接管自愈，不等
    /// 90 秒视图兜底（视图不在场时兜底根本不跑）
    static let staleInProgressLimit: TimeInterval = 40

    func begin(now: Date = Date()) -> UUID? {
        if phase == .requesting || phase == .reading {
            let started = phaseStartedAt ?? .distantPast
            guard now.timeIntervalSince(started)
                >= Self.staleInProgressLimit
            else { return nil }
            // 陈旧进行态：旧轮 token 作废（其迟到
            // update 被 token 围栏挡下），新轮接管
        }
        token = UUID()
        phase = .requesting
        phaseStartedAt = now
        return token
    }

    func update(_ value: Phase, token: UUID, now: Date = Date()) {
        guard self.token == token else { return }
        phase = value
        // 转 reading 重新起算陈旧钟（生成段与读取段
        // 各自有界）；落定清钟
        phaseStartedAt = value == .reading ? now : nil
    }

    /// 本轮所有者早退复位（切账号/换配置 guard）：
    /// 相位立即回 nil、token 作废，下一记 begin 不
    /// 被上一轮残留卡死。只认本轮 token，不许误清
    /// 已被新轮接管的相位
    func abandon(token: UUID) {
        guard self.token == token,
              phase == .requesting || phase == .reading
        else { return }
        self.token = UUID()
        phase = nil
        phaseStartedAt = nil
    }

    func failIfHung(token: UUID) {
        guard self.token == token, phase == .requesting || phase == .reading else { return }
        // 这次请求失去前台进度所有权。底层网络任务即使
        // 稍后返回，也不能把失败提示覆写成永久转圈。
        self.token = UUID()
        phase = .failed(L10n.string("更新等待时间较长，当前进度无法确认。可以重试。"))
        phaseStartedAt = nil
    }

    func clear() {
        token = UUID()
        phase = nil
        phaseStartedAt = nil
    }

    /// 下拉刷新服务端生成等待上限：工作区路径触发定时任务同步回执、超时 600 秒，
    /// 原生路径默认 60 秒；前台手势不等那么久，超时即按失败收口（服务端任务继续
    /// 跑，文件落盘后下次下拉即读到新内容）。视图侧 90 秒兜底是第二道网。
    nonisolated static let generationTimeout: Duration = .seconds(30)

    /// 生成超时哨兵：只用于把“等太久”与服务端报错区分开。
    enum GenerationTimeoutError: Error { case timedOut }

    /// 在上限内跑一次服务端生成；超时取消底层请求并抛 GenerationTimeoutError。
    /// 两个子任务都不把取消当错误往外抛，组退出时不改写胜负。
    nonisolated static func awaitGeneration(
        _ work: @escaping @Sendable () async throws -> Void
    ) async throws {
        let finished = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await work()
                    return true
                } catch is CancellationError {
                    return false
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: generationTimeout)
                    return false
                } catch {
                    return true
                }
            }
            let first = try await group.next() ?? true
            group.cancelAll()
            return first
        }
        if !finished { throw GenerationTimeoutError.timedOut }
    }

    /// 等本轮刷新落到 finished/failed 再返回，供胶囊
    /// 水滴 onRefresh 等真实完成（指示随本轮落点消失）。
    /// 生成上限 30 秒＋重拉读数，硬上限 32 秒必返回——
    /// 账号切换等早退路径（相位停在 requesting 不再更
    /// 新）也不许指示常转；90 秒视图兜底是第二道网。
    func waitUntilSettled() async {
        let deadline = Date().addingTimeInterval(32)
        while phase == .requesting || phase == .reading {
            if Date() >= deadline { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}

struct ContentRefreshNotice: View {
    let feedback: ContentRefreshFeedback
    var onRetry: () -> Void = {}
    /// 水滴指示期间压住进行中行：下拉刷新由胶囊水滴自带
    /// 「正在刷新…」指示，toast 的「正在请求更新…／正在读取
    /// 最新内容…」再同时出现即两套提示重叠。只压进行中行；
    /// 落定行（已更新／失败）仍由 toast 报。
    var suppressInProgress: Bool = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @ViewBuilder var body: some View {
        if let phase = feedback.phase,
           !(suppressInProgress && (phase == .requesting || phase == .reading)) {
            // 2026-12-07 改版：整宽横幅改顶部浮层 toast。锚点
            // 零高不占版面、内容不被推挤；胶囊带阴影浮在内容
            // 之上。落定（完成／失败）都自动消失（约 4 秒，
            // VoiceOver 例外与旧口径同），不再留手动 ✕ 与
            // 常驻失败行。
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .top) {
                    toastCapsule(phase)
                        .padding(.top, 8)
                }
                .task(id: phase) {
                    let token = feedback.token
                    switch phase {
                    case .requesting, .reading:
                        try? await Task.sleep(for: .seconds(90))
                        if !Task.isCancelled { feedback.failIfHung(token: token) }
                    case .finished, .failed:
                        guard !voiceOver else { return }
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled && feedback.token == token { feedback.clear() }
                    }
                }
        }
    }

    private func toastCapsule(_ phase: ContentRefreshFeedback.Phase) -> some View {
        HStack(spacing: 8) {
            switch phase {
            case .requesting, .reading:
                ProgressView().controlSize(.small)
                Text(phase == .reading ? L10n.string("正在读取最新内容…") : L10n.string("正在请求更新…"))
            case .finished(let count):
                Image(systemName: "checkmark.circle")
                Text(count > 0 ? L10n.format("已更新，新增 %@ 条", String(count)) : L10n.string("已检查，暂无新增内容"))
            case .failed(let message):
                Image(systemName: "exclamationmark.circle")
                Text(message)
                Button(L10n.string("重试"), action: onRetry)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .font(.subheadline)
        .foregroundStyle(DesignTokens.primaryText)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(DesignTokens.cardSurface, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
