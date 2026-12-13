import OneDayCore
import SwiftUI

/// 空状态组件（全面原生统一）：直接委托系统原生
/// `ContentUnavailableView`，保持所有业务页与设计
/// 层空态视觉一致、字体与图标随 Dynamic Type 自动适配。
public struct ODEmptyState<Actions: View>: View {
    @Environment(\.locale) private var locale
    private let title: String
    private let systemImage: String
    private let description: String?
    private let actions: Actions

    public init(
        _ title: String,
        systemImage: String,
        description: String? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.actions = actions()
    }

    public var body: some View {
        ContentUnavailableView {
            Label(L10n.string(title, locale: locale), systemImage: systemImage)
        } description: {
            if let description {
                Text(L10n.string(description, locale: locale))
            }
        } actions: {
            actions
        }
    }
}

extension ODEmptyState where Actions == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        description: String? = nil
    ) {
        self.init(
            title, systemImage: systemImage,
            description: description
        ) { EmptyView() }
    }
}

/// The standard full-page connection or loading error with a retry action.
public struct ODLoadUnavailableState: View {
    public enum Reason {
        case disconnected
        case failed(title: LocalizedStringKey)
    }

    private let reason: Reason
    private let message: String
    private let retry: () -> Void

    public init(_ reason: Reason, message: String, retry: @escaping () -> Void) {
        self.reason = reason
        self.message = message
        self.retry = retry
    }

    public var body: some View {
        let title: LocalizedStringKey
        let icon: String
        let actionTitle: LocalizedStringKey
        switch reason {
        case .disconnected:
            (title, icon, actionTitle) = ("还没连上你的服务", "link.badge.plus", "重新检查")
        case .failed(let failureTitle):
            (title, icon, actionTitle) = (failureTitle, "exclamationmark.triangle", "重试")
        }
        return ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(message)
        } actions: {
            Button(actionTitle, action: retry)
                .buttonStyle(.bordered)
        }
    }
}
