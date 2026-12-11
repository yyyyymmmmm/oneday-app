import Foundation
import OneDayCore

/// 实时变更订阅（治本一期第 7 条）：看板接上游
/// kanban 插件 WS `/api/plugins/kanban/events`、
/// 定时接 gateway WS `cron.changed` 事件，替代
/// 轮询。两路共用本订阅器：票据经既有
/// issueWebSocketTicket 签发，断线指数退避重连
/// （1s 起、15s 封顶），重连后由调用方回读一次
/// 对账（onReconnect），不靠定时拉取兜底。
///
/// 注：gateway WS 连接层本体为一期线 B 交付面；
/// 本订阅器是看板/定时两面的事件消费口，合流时
/// 若线 B 提供共享 socket，cron.changed 改挂其
/// 事件分发、本文件只留 kanban /events 一路。
@MainActor
final class LiveChangeSubscription {
    private var task: Task<Void, Never>?
    private var socketTask: URLSessionWebSocketTask?
    private(set) var subscriptionKey: String?

    /// 启动（同 key 幂等；key 变先停旧）。
    /// - path: WS 路径（如 /api/plugins/kanban/events）
    /// - query: 额外 query（board/since 等），ticket 自动带
    /// - capabilitiesFrame: gateway socket 必发的
    ///   client.capabilities 首帧（kanban 插件路为 nil）
    func start(
        appState: AppState,
        key: String,
        path: String,
        query: [URLQueryItem] = [],
        capabilitiesFrame: String? = nil,
        onFrame: @escaping @MainActor (String) -> Void,
        onReconnect: @escaping @MainActor () -> Void
    ) {
        guard !appState.isDemo, appState.config != nil else { return }
        if subscriptionKey == key, task != nil { return }
        stop()
        subscriptionKey = key
        task = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(
                appState: appState, path: path, query: query,
                capabilitiesFrame: capabilitiesFrame,
                onFrame: onFrame, onReconnect: onReconnect
            )
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        socketTask?.cancel(with: .goingAway, reason: nil)
        socketTask = nil
        subscriptionKey = nil
    }

    private func runLoop(
        appState: AppState,
        path: String,
        query: [URLQueryItem],
        capabilitiesFrame: String?,
        onFrame: @escaping @MainActor (String) -> Void,
        onReconnect: @escaping @MainActor () -> Void
    ) async {
        var backoffSeconds: Double = 1
        var firstConnect = true
        while !Task.isCancelled {
            guard let config = appState.config else { return }
            do {
                let ticket = try await appState.performAdmin { client, cfg in
                    try await client.issueWebSocketTicket(config: cfg)
                }
                var items = query
                items.append(URLQueryItem(name: "ticket", value: ticket))
                guard let wsURL = HermesNativeDisplayBridge.webSocketURL(
                    base: config.endpoint(path), query: items
                ) else { return }
                let socket = URLSession.shared.webSocketTask(with: wsURL)
                socketTask = socket
                socket.resume()
                if let capabilitiesFrame {
                    try await socket.send(.string(capabilitiesFrame))
                }
                backoffSeconds = 1
                if !firstConnect { onReconnect() }
                firstConnect = false
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    switch message {
                    case .string(let text):
                        onFrame(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            onFrame(text)
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(backoffSeconds))
                backoffSeconds = min(backoffSeconds * 2, 15)
            }
        }
    }

    /// kanban /events 帧解析：{"events":[...],"cursor":N}
    /// 返回事件数与新游标；非该形态回 nil。
    nonisolated static func kanbanEventFrame(
        _ text: String
    ) -> (count: Int, cursor: Int?)? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
                  as? [String: Any],
              let events = obj["events"] as? [Any] else { return nil }
        return (events.count, (obj["cursor"] as? NSNumber)?.intValue)
    }

    /// gateway 事件帧类型：顶层 type / params.type /
    /// method 三形态都认（canonical 与 legacy 信封）。
    nonisolated static func gatewayEventType(
        _ text: String
    ) -> String? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
                  as? [String: Any] else { return nil }
        if let type = obj["type"] as? String { return type }
        if let params = obj["params"] as? [String: Any],
           let type = params["type"] as? String { return type }
        return obj["method"] as? String
    }
}
