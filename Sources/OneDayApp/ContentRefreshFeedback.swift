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
    private(set) var settledAt: Date?
    /// 本轮进行态起始时刻（begin/转 reading 时记）：
    /// begin 自愈判陈旧用，见 staleInProgressLimit
    private var phaseStartedAt: Date?

    static let staleInProgressLimit: TimeInterval = 40
    nonisolated static let foregroundLimit: Duration = .seconds(10)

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
        settledAt = nil
        phaseStartedAt = now
        return token
    }

    func update(_ value: Phase, token: UUID, now: Date = Date()) {
        guard self.token == token else { return }
        phase = value
        switch value {
        case .requesting, .reading:
            phaseStartedAt = now
            settledAt = nil
        case .finished, .failed:
            phaseStartedAt = nil
            settledAt = now
        }
    }

    /// 本轮所有者早退复位（切账号/换配置 guard）：
    /// 相位立即回 nil、token 作废，下一记 begin 不
    /// 被上一轮残留卡死。只认本轮 token，不许误清
    /// 已被新轮接管的相位
    func abandon(token: UUID) {
        guard self.token == token,
              phase == .requesting || phase == .reading
        else { return }
        clear()
    }

    func failIfHung(token: UUID) {
        guard self.token == token, phase == .requesting || phase == .reading else { return }
        // 这次请求失去前台进度所有权。底层网络任务即使
        // 稍后返回，也不能把失败提示覆写成永久转圈。
        self.token = UUID()
        update(.failed(L10n.string("更新等待时间较长，当前进度无法确认。可以重试。")), token: self.token)
    }

    func clear() {
        token = UUID()
        phase = nil
        phaseStartedAt = nil
        settledAt = nil
    }

    func finishReading(_ result: Phase, token: UUID) {
        guard phase == .reading else { return }
        update(result, token: token)
    }

    func waitUntilSettled(limit: Duration = ContentRefreshFeedback.foregroundLimit) async {
        let token = self.token
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while self.token == token, (phase == .requesting || phase == .reading) {
            guard clock.now < deadline else {
                failIfHung(token: token)
                return
            }
            do { try await clock.sleep(for: .milliseconds(100)) } catch { return }
        }
    }
}

struct ContentRefreshNotice: View {
    let feedback: ContentRefreshFeedback
    let onRetry: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var notice: (message: String, failed: Bool)? {
        switch feedback.phase {
        case .finished(let count):
            let message = count > 0
                ? L10n.format("已更新，新增 %@ 条", String(count))
                : L10n.string("已检查，暂无新增内容")
            return (message, false)
        case .failed(let message):
            return (message, true)
        case .none, .requesting, .reading:
            return nil
        }
    }

    var body: some View {
        Color.clear
            .frame(height: 0)
            .overlay(alignment: .top) {
                if let notice, let settledAt = feedback.settledAt {
                    let token = feedback.token
                    FloatingToastView(
                        message: notice.message,
                        tone: notice.failed ? .error : .info,
                        actionTitle: notice.failed ? L10n.string("重试") : nil,
                        onAction: notice.failed ? onRetry : nil,
                        onDismiss: { if feedback.token == token { feedback.clear() } }
                    )
                    .padding(.top, 8)
                    .task(id: token) {
                        let duration = notice.failed ? (voiceOver ? 10.0 : 6.0)
                            : (voiceOver ? 5.0 : AppToast.standardDuration)
                        let remaining = settledAt.addingTimeInterval(duration).timeIntervalSinceNow
                        if remaining > 0 {
                            A11yAnnouncer.announce(notice.message)
                            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                        }
                        if feedback.token == token { feedback.clear() }
                    }
                }
            }
    }
}
