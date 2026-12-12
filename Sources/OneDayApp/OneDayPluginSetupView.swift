import Combine
import OneDayCore
import SwiftUI

/// 动态、点子与插件列表共享探测结果。账号变更时清除上一个服务器的结果。
@MainActor
final class OneDayPluginSetupSession: ObservableObject {
    static let shared = OneDayPluginSetupSession()

    let store = OneDayPluginSetupStore()
    private var lastConfig: ServerConfig?
    private var lastProbeAt: Date?
    private var storeCancellable: AnyCancellable?

    private init() {
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
    }

    var needsAttention: Bool {
        switch store.state {
        case .notInstalled, .installedDisabled, .updateAvailable:
            return true
        default:
            return false
        }
    }

    func probeIfNeeded(config: ServerConfig?, force: Bool = false) async {
        if config != lastConfig {
            store.reset()
            lastConfig = config
            lastProbeAt = nil
        }
        guard let config else { return }
        if !force, let lastProbeAt, Date().timeIntervalSince(lastProbeAt) < 60 {
            switch store.state {
            case .unknown, .unreachable: break
            default: return
            }
        }
        await store.probe(config: config)
        if config == lastConfig, !Task.isCancelled { lastProbeAt = Date() }
    }
}

struct OneDayPluginSetupEmptyState: View {
    @ObservedObject private var session = OneDayPluginSetupSession.shared
    let featureName: String
    let onOpenSetup: () -> Void
    let onRetry: () -> Void

    private var detail: String {
        switch session.store.state {
        case .installedDisabled:
            return "有天插件已安装，启用后即可使用\(featureName)。"
        case .updateAvailable(let current, let target):
            return "当前插件版本为 \(current)，请在部署中心更新到 \(target) 或更高版本。"
        default:
            return "请在部署中心安装有天插件，安装后即可使用\(featureName)。聊天不受影响。"
        }
    }

    var body: some View {
        ContentUnavailableView {
            Label("\(featureName)需要有天插件", systemImage: "shippingbox")
        } description: {
            Text(detail)
        } actions: {
            Button("打开部署中心", action: onOpenSetup)
                .buttonStyle(.borderedProminent)
            Button("重新检查", action: onRetry)
                .buttonStyle(.bordered)
        }
    }
}
