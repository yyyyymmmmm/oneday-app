import Foundation
import Network
import OneDayCore
import os

/// 网络路径变化观察（2026-12-12 重连治本，抄 HQ
/// PathWatcher）：签名＝可达性＋实际在用接口类型集
/// （usesInterfaceType，不是 availableInterfaces
/// 全集），变化后沉降 2 秒才上报、抖动合并，四分类
/// （lost/restored/replaced/verify，判定在 Core
/// GatewayPathChange）直达 GatewaySyncClient 处置，
/// 不再只催 HTTP 探活。首报只播种基线。
///
/// 回调隔离（硬验收）：NWPathMonitor 在自家队列
/// 投递 pathUpdateHandler——本类非隔离，handler
/// 闭包不继承 actor 隔离，只碰 OSAllocatedUnfairLock
/// 护着的转手盒，跨界走 @Sendable 闭包由注册方
/// 跳回主隔离；沉降定时器同在 monitor 队列。
final class NetworkPathObserver: @unchecked Sendable {
    static let shared = NetworkPathObserver()

    private struct PathSnapshot: @unchecked Sendable {
        var started = false
        var satisfied: Bool?
        var interfaces: Set<String> = []
        var settleWork: DispatchWorkItem?
        var pendingChange: GatewayPathChange = .none
    }

    private let box = OSAllocatedUnfairLock(
        initialState: PathSnapshot()
    )
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(
        label: "site.didichou.oneday.path-observer"
    )

    private init() {}

    /// 启动（幂等：只认第一次注册的回调）。
    func start(
        onChange: @escaping @Sendable (GatewayPathChange) -> Void
    ) {
        let shouldStart = box.withLock { state -> Bool in
            if state.started { return false }
            state.started = true
            return true
        }
        guard shouldStart else { return }
        monitor.pathUpdateHandler = { [box, queue] path in
            let nowSatisfied = path.status == .satisfied
            let interfaces: Set<String> = Set(
                [
                    NWInterface.InterfaceType.wifi, .cellular,
                    .wiredEthernet, .loopback, .other,
                ].filter { path.usesInterfaceType($0) }
                    .map { String(describing: $0) })
            box.withLock { state in
                let change = GatewayPathChange.classify(
                    wasSatisfied: state.satisfied,
                    nowSatisfied: nowSatisfied,
                    oldInterfaces: state.interfaces,
                    newInterfaces: interfaces)
                state.satisfied = nowSatisfied
                state.interfaces = interfaces
                guard change != .none else { return }
                // 沉降 2 秒合并抖动：新变化覆盖待报的
                // （lost 后立刻 restored 只报 restored，
                // 不先杀连接再重拨一轮风暴）
                state.pendingChange = change
                state.settleWork?.cancel()
                let item = DispatchWorkItem {
                    let pending = box.withLock { state in
                        let value = state.pendingChange
                        state.pendingChange = .none
                        state.settleWork = nil
                        return value
                    }
                    if pending != .none {
                        onChange(pending)
                    }
                }
                state.settleWork = item
                queue.asyncAfter(
                    deadline: .now() + 2, execute: item)
            }
        }
        monitor.start(queue: queue)
    }
}
