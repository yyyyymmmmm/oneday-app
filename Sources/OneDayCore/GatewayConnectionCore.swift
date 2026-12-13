import Foundation
import Synchronization

/// 连接核骨架（整层替换第二层，照 HQ ConnectionSupport）：
/// Broadcast 多播出口 + ReplayBook 式 seq 投递前设防。
/// 旧形态（onX 单赋值回调族 + eventSubscribers 字典 +
/// 先投后记水位）整删，投递权归本核。

/// 多播：任意个 AsyncStream 订阅者，各自从订阅时起
/// 收全部元素；wants 过滤在入队前判（照 HQ Broadcast）。
public nonisolated final class GatewayBroadcast<Element: Sendable>: Sendable {
    private struct Subscriber {
        var continuation: AsyncStream<Element>.Continuation
        var wants: (@Sendable (Element) -> Bool)?
    }
    private struct State {
        var next = 0
        var subscribers: [Int: Subscriber] = [:]
        var finished = false
    }
    private let state = Mutex(State())

    public init() {}

    public func subscribe(
        where wants: (@Sendable (Element) -> Bool)? = nil
    ) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Element.self, bufferingPolicy: .unbounded)
        let id: Int? = state.withLock { state in
            guard !state.finished else { return nil }
            let id = state.next
            state.next += 1
            state.subscribers[id] = Subscriber(
                continuation: continuation, wants: wants)
            return id
        }
        guard let id else { continuation.finish(); return stream }
        continuation.onTermination = { [weak self] _ in
            self?.drop(id)
        }
        return stream
    }

    public func yield(_ element: Element) {
        let targets = state.withLock { state in
            state.subscribers.values
                .filter { $0.wants?(element) ?? true }
                .map(\.continuation)
        }
        for continuation in targets { continuation.yield(element) }
    }

    /// 断连收口：全部订阅流 finish，消费者醒来走
    /// receipt 对账，不在死流上等帧。之后可再订阅
    /// （新连接代次），故 finish 后重置 finished 旗。
    public func finishAll() {
        let all = state.withLock { state in
            defer { state.subscribers.removeAll() }
            return state.subscribers.values.map(\.continuation)
        }
        all.forEach { $0.finish() }
    }

    public var subscriberCount: Int {
        state.withLock { $0.subscribers.count }
    }

    private func drop(_ id: Int) {
        _ = state.withLock { $0.subscribers.removeValue(forKey: id) }
    }
}

/// seq 投递前设防（照 HQ ReplayBook accept/park/release/gap）：
/// 每会话游标＝已投递最高 seq；重复帧（seq≤游标）不投；
/// 回放期间直播帧停车、回放完去重释放；直播跳号
/// （seq>游标+1）停车并报 gap 待补帧；停车超预算报
/// overBudget 由连接层丢 socket 重回放（游标未动）。
/// 水位落盘账（GatewayWatermarkBook）保留为持久层，
/// 本门游标由账本播种、投递成功后回写账本。
public struct GatewaySeqGate: Sendable {
    public struct ParkedFrame: Sendable {
        public var sessionID: String
        public var seq: Int
        public var data: Data
        public init(sessionID: String, seq: Int, data: Data) {
            self.sessionID = sessionID
            self.seq = seq
            self.data = data
        }
    }

    public enum LiveVerdict: Equatable, Sendable {
        case deliver
        case duplicate
        case parked
        case gapParked
        case overBudget
    }

    public static let parkedFrameBudget = 2048
    public static let parkedByteBudget = 4 << 20

    private var cursors: [String: Int] = [:]
    private var parked: [String: [ParkedFrame]] = [:]
    private var parkedSizes: [String: Int] = [:]
    public private(set) var parkedCount = 0
    public private(set) var parkedBytes = 0

    public init() {}

    public func cursor(sessionID: String) -> Int? {
        cursors[sessionID]
    }

    public func isParked(_ sessionID: String) -> Bool {
        parked[sessionID] != nil
    }

    /// 账本播种游标（冷启/重连 ready 时）：只进不退。
    public mutating func seed(sessionID: String, seq: Int) {
        if let last = cursors[sessionID], seq <= last { return }
        cursors[sessionID] = seq
    }

    /// 开始停车一会话直播帧（hello 回放/gap 补帧期间）。
    public mutating func park(_ sessionID: String) {
        if parked[sessionID] == nil { parked[sessionID] = [] }
    }

    /// 直播帧判定（投递前）：deliver 才许交消费者，
    /// 且调用方投递后须 noteDelivered 推进游标——
    /// 判定与推进同临界区由 actor 版保证原子。
    public mutating func live(
        sessionID: String, seq: Int?, data: Data
    ) -> LiveVerdict {
        guard let seq, !sessionID.isEmpty else { return .deliver }
        if parked[sessionID] != nil {
            return hold(sessionID: sessionID, seq: seq, data: data)
        }
        if let last = cursors[sessionID] {
            if seq <= last { return .duplicate }
            if seq > last + 1 {
                park(sessionID)
                let verdict = hold(
                    sessionID: sessionID, seq: seq, data: data)
                return verdict == .overBudget ? .overBudget : .gapParked
            }
        }
        cursors[sessionID] = seq
        return .deliver
    }

    private mutating func hold(
        sessionID: String, seq: Int, data: Data
    ) -> LiveVerdict {
        parked[sessionID]?.append(ParkedFrame(
            sessionID: sessionID, seq: seq, data: data))
        parkedCount += 1
        parkedBytes += data.count
        parkedSizes[sessionID, default: 0] += data.count
        return parkedCount > Self.parkedFrameBudget
            || parkedBytes > Self.parkedByteBudget
            ? .overBudget : .parked
    }

    /// 回放帧判定：只放行游标之后的，推进游标。
    /// 与直播同门去重，删旧 appliedSeqs 本地集。
    public mutating func acceptReplayed(
        sessionID: String, seq: Int
    ) -> Bool {
        if let last = cursors[sessionID], seq <= last { return false }
        cursors[sessionID] = seq
        return true
    }

    /// 回放结束释放停车帧：去重后按 seq 序交回，
    /// 游标随释放推进（帧本体由调用方同入口重投，
    /// 重投时走 replayed 路径不再二次判定）。
    public mutating func release(_ sessionID: String) -> [ParkedFrame] {
        guard let frames = parked.removeValue(forKey: sessionID)
        else { return [] }
        parkedCount -= frames.count
        parkedBytes -= parkedSizes.removeValue(forKey: sessionID) ?? 0
        if parked.isEmpty {
            parkedSizes.removeAll(); parkedCount = 0; parkedBytes = 0
        }
        var out: [ParkedFrame] = []
        for frame in frames.sorted(by: { $0.seq < $1.seq }) {
            if acceptReplayed(sessionID: sessionID, seq: frame.seq) {
                out.append(frame)
            }
        }
        return out
    }

    /// socket 关闭：停车帧丢弃（seq 在游标之上，
    /// 下次回放带回），游标保留。
    public mutating func socketClosed() {
        parked.removeAll(); parkedSizes.removeAll()
        parkedCount = 0; parkedBytes = 0
    }

    /// epoch 变更/截断：忘掉该会话游标与停车。
    public mutating func forget(_ sessionID: String) {
        cursors[sessionID] = nil
        if let frames = parked.removeValue(forKey: sessionID) {
            parkedCount -= frames.count
            parkedBytes -= parkedSizes.removeValue(forKey: sessionID) ?? 0
        }
    }
}

/// 连接核 actor：seq 门判定离主线程串行执行，
/// 判定+游标推进原子（照 HQ actor GatewayConnection
/// 骨架；帧解析/分发仍在泵序内，不乱序）。
public actor GatewayConnectionCore {
    private var gate = GatewaySeqGate()

    public init() {}

    public func seed(sessionID: String, seq: Int) {
        gate.seed(sessionID: sessionID, seq: seq)
    }

    public func seed(book: GatewayWatermarkBook) {
        for (sessionID, mark) in book.marks {
            gate.seed(sessionID: sessionID, seq: mark.seq)
        }
    }

    public func park(_ sessionID: String) { gate.park(sessionID) }

    public func live(
        sessionID: String, seq: Int?, data: Data
    ) -> GatewaySeqGate.LiveVerdict {
        gate.live(sessionID: sessionID, seq: seq, data: data)
    }

    public func acceptReplayed(sessionID: String, seq: Int) -> Bool {
        gate.acceptReplayed(sessionID: sessionID, seq: seq)
    }

    public func release(
        _ sessionID: String
    ) -> [GatewaySeqGate.ParkedFrame] {
        gate.release(sessionID)
    }

    public func socketClosed() { gate.socketClosed() }
    public func forget(_ sessionID: String) { gate.forget(sessionID) }
    public func cursor(sessionID: String) -> Int? {
        gate.cursor(sessionID: sessionID)
    }
}
