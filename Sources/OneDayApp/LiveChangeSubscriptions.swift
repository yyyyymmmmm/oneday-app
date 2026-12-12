import Foundation
import Observation
import OneDayCore

/// Kanban 插件事件订阅。Dashboard 票据只在此连接使用。
/// 重连后回读，心跳超时或断线时按退避策略重试。
@MainActor
@Observable
final class LiveChangeSubscription {
    @ObservationIgnored
    private var task: Task<Void, Never>?
    @ObservationIgnored
    private var socketTask: URLSessionWebSocketTask?
    @ObservationIgnored
    private var generation = 0
    private(set) var subscriptionKey: String?
    /// socket ping 已通（真连通才置位，刚 resume
    /// 不算——半开时不许假活）
    private(set) var isConnected = false
    /// 最近一次断线原因（人话，管理页呈现用；
    /// ping 通即清）
    private(set) var lastError: String?

    /// 启动（同 key 幂等；key 变先停旧）。
    /// - path: WS 路径（如 /api/plugins/kanban/events）
    /// - query: 额外 query（board/since 等），ticket 自动带
    func start(
        appState: AppState,
        key: String,
        path: String,
        query: [URLQueryItem] = [],
        onFrame: @escaping @MainActor (String) -> Void,
        onReconnect: @escaping @MainActor () -> Void
    ) {
        guard !appState.isDemo, appState.config != nil else { return }
        if subscriptionKey == key, task != nil { return }
        stop()
        subscriptionKey = key
        generation += 1
        let gen = generation
        task = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(
                appState: appState, path: path, query: query,
                onFrame: onFrame, onReconnect: onReconnect
            )
            // 任务退出必清幂等位（只清自己这一代，
            // 不许旧任务清掉新 start 的位）：同 key
            // 后续 start 必须能重启订阅
            if self.generation == gen {
                self.task = nil
                self.subscriptionKey = nil
                self.socketTask = nil
                self.isConnected = false
            }
        }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        socketTask?.cancel(with: .goingAway, reason: nil)
        socketTask = nil
        subscriptionKey = nil
        isConnected = false
        lastError = nil
    }

    private func runLoop(
        appState: AppState,
        path: String,
        query: [URLQueryItem],
        onFrame: @escaping @MainActor (String) -> Void,
        onReconnect: @escaping @MainActor () -> Void
    ) async {
        var backoffSeconds: Double = 1
        var firstConnect = true
        while !Task.isCancelled {
            do {
                // config 暂缺/URL 构造失败不裸 return
                // 占死幂等位：抛错进退避重试，配置恢复
                // 后自愈；stop() 取消即退出并清位
                guard let config = appState.config else {
                    throw URLError(.notConnectedToInternet)
                }
                let ticket = try await appState.performAdmin { client, cfg in
                    try await client.issueWebSocketTicket(config: cfg)
                }
                var items = query
                items.append(URLQueryItem(name: "ticket", value: ticket))
                guard let wsURL = HermesNativeDisplayBridge.webSocketURL(
                    base: config.endpoint(path), query: items
                ) else { throw URLError(.badURL) }
                let socket = URLSession.shared.webSocketTask(with: wsURL)
                socketTask = socket
                socket.resume()
                // 半开探活：20 秒一 ping、10 秒无 pong
                // cancel socket，receive 随即抛错进退避
                // 重连——不许静默停在旧数据上
                let heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(20))
                        guard !Task.isCancelled else { return }
                        let alive = await GatewaySyncClient.ping(
                            socket, timeout: 10
                        )
                        guard !Task.isCancelled else { return }
                        if !alive {
                            self?.lastError =
                                "实时更新已断开，正在重连"
                            socket.cancel(
                                with: .goingAway, reason: nil
                            )
                            return
                        }
                    }
                }
                defer { heartbeat.cancel() }
                // ping 通才算真连通（kanban 路无事件时
                // 可能长期无帧，不能等首帧判活）：此时
                // 才重置退避、清错误、触发重连对账——
                // 刚 resume 就重置会 1 秒周期反复重连
                let alive = await GatewaySyncClient.ping(
                    socket, timeout: 5
                )
                guard alive, !Task.isCancelled else {
                    throw URLError(.networkConnectionLost)
                }
                backoffSeconds = 1
                isConnected = true
                lastError = nil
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
                isConnected = false
                lastError = "实时更新已断开，正在重连"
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
}
