import SwiftUI

/// 全 App 轻提示载荷（顶部悬浮胶囊，2.2s 自动消失）。
/// 表单校验继续用 InlineError；网络/操作结果走本 Toast。
public struct AppToast: Equatable, Sendable {
    public static let standardDuration: TimeInterval = 2.2

    public var message: String
    public var tone: FloatingToastView.Tone

    public init(
        _ message: String,
        tone: FloatingToastView.Tone = .info
    ) {
        self.message = message
        self.tone = tone
    }

    public static func info(_ message: String) -> AppToast {
        AppToast(message, tone: .info)
    }

    public static func error(_ message: String) -> AppToast {
        AppToast(message, tone: .error)
    }
}

/// 顶部悬浮 Toast 修饰：不占布局流、上滑可消、超时自清。
public struct AppToastOverlay: ViewModifier {
    @Binding var toast: AppToast?
    var duration: TimeInterval

    public init(
        toast: Binding<AppToast?>,
        duration: TimeInterval = AppToast.standardDuration
    ) {
        self._toast = toast
        self.duration = duration
    }

    public func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let toast {
                    FloatingToastView(
                        message: toast.message,
                        tone: toast.tone,
                        onDismiss: {
                            withAnimation(.easeOut(duration: 0.22)) {
                                self.toast = nil
                            }
                        }
                    )
                    .padding(.top, 8)
                    .transition(
                        .move(edge: .top).combined(with: .opacity)
                    )
                    .zIndex(999)
                }
            }
            .animation(
                .spring(response: 0.34, dampingFraction: 0.82),
                value: toast
            )
            .task(id: toast) {
                guard toast != nil else { return }
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.22)) {
                    toast = nil
                }
            }
    }
}

/// 字符串绑定便捷口（默认 info 语气）
public struct AppToastMessageOverlay: ViewModifier {
    @Binding var message: String?
    var tone: FloatingToastView.Tone
    var duration: TimeInterval

    public init(
        message: Binding<String?>,
        tone: FloatingToastView.Tone = .info,
        duration: TimeInterval = AppToast.standardDuration
    ) {
        self._message = message
        self.tone = tone
        self.duration = duration
    }

    public func body(content: Content) -> some View {
        content.modifier(
            AppToastOverlay(
                toast: Binding(
                    get: {
                        message.map { AppToast($0, tone: tone) }
                    },
                    set: { next in
                        message = next?.message
                    }
                ),
                duration: duration
            )
        )
    }
}

public extension View {
    /// 顶部悬浮 Toast（推荐：成功/失败分语气）
    func appToast(
        _ toast: Binding<AppToast?>,
        duration: TimeInterval = AppToast.standardDuration
    ) -> some View {
        modifier(AppToastOverlay(toast: toast, duration: duration))
    }

    /// 顶部悬浮 Toast（纯文案，默认 info）
    func appToast(
        _ message: Binding<String?>,
        tone: FloatingToastView.Tone = .info,
        duration: TimeInterval = AppToast.standardDuration
    ) -> some View {
        modifier(
            AppToastMessageOverlay(
                message: message, tone: tone, duration: duration
            )
        )
    }
}

/// 列表首屏骨架：3–4 行浅灰占位，避免裸转圈闪跳。
public struct ListSkeletonPlaceholder: View {
    public var rows: Int
    public var showsAvatar: Bool

    public init(rows: Int = 4, showsAvatar: Bool = true) {
        self.rows = rows
        self.showsAvatar = showsAvatar
    }

    public var body: some View {
        VStack(spacing: OneDayMetrics.spacingM) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: OneDayMetrics.spacingSM) {
                    if showsAvatar {
                        Circle()
                            .fill(DesignTokens.cardSurface)
                            .frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(
                            cornerRadius: 4, style: .continuous
                        )
                        .fill(DesignTokens.cardSurface)
                        .frame(height: 12)
                        .frame(maxWidth: .infinity)
                        RoundedRectangle(
                            cornerRadius: 4, style: .continuous
                        )
                        .fill(DesignTokens.cardSurface.opacity(0.7))
                        .frame(width: 140, height: 10)
                    }
                }
                .padding(.horizontal, OneDayMetrics.spacingSM)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingM)
        .redacted(reason: .placeholder)
        .accessibilityLabel("正在加载")
    }
}
