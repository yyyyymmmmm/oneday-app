import Foundation

// MARK: - WS 连接层 + 增量同步 + 恢复/staged 纯逻辑（一期第 3/4/6 条）
//
// 依据：上游 canonical authority 契约（client.hello /
// session.events.since / sessions.changed，tui_gateway/contracts/
// canonical_hello.py、liveness.py、canonical_sessions.py、events.py）与
// 零期真实例实抓帧形（phase0-ready.md）。本文件只放可单测的纯判定：
// 帧拼装/解析、水位账、补帧三场景判定、重连梯、恢复三段夹逼计划、
// staged 宽限与后台 grace 策略。socket 本体在 App 层
// （GatewaySyncClient），发送本期仍走 runs，本层只做只读同步。

/// WS 重连梯（学 HQ ConnectionSupport）：full-jitter，
/// 基 0.3s 指数翻倍、15s 封顶，实际延迟 = U(0, cap)。
public enum GatewayReconnectLadder {
    public static let baseSeconds = 0.3
    public static let capSeconds = 15.0
    /// HQ ConnectionSupport.stableOpenSeconds：socket
    /// 开满 5 秒才算真连上过，断开时阶梯清零；
    /// 接上即死的继续爬梯防打爆服务器（2026-12-12
    /// 重连治本：旧口径 attempt 永不重置、封顶永久化）。
    public static let stableOpenSeconds = 5.0
    /// HQ 快拨下限：上次拨号失败后至少隔 200ms
    /// 再拨（退避 base0.3/上限15/全抖动不变），
    /// 恢复成本不许被固定 1 秒地板垫高。
    public static let minRedialSeconds = 0.2
    /// HQ ticketTimeout 阶梯（连超时才升档）。
    public static func ticketTimeoutSeconds(
        afterTimeouts count: Int
    ) -> Double {
        switch max(0, count) {
        case 0: return 8
        case 1: return 15
        default: return 20
        }
    }
    /// 断开后下一次 attempt：开满 stableOpen 清零，
    /// 否则在原档上 +1（旧「connectOnce 正常返回才
    /// 清零」是死代码——结尾恒抛错，整删）。
    public static func nextAttempt(
        attempt: Int, openedSeconds: Double?
    ) -> Int {
        if let openedSeconds,
           openedSeconds >= stableOpenSeconds {
            return 0
        }
        return max(0, attempt) + 1
    }

    /// 第 attempt 次重连（0 起）的抖动上限。
    public static func ceiling(attempt: Int) -> Double {
        let n = max(0, attempt)
        // 0.3 * 2^6 = 19.2 已超封顶，指数钳在 6 防溢出。
        return min(capSeconds, baseSeconds * pow(2.0, Double(min(n, 6))))
    }

    /// random01 ∈ [0,1] 由调用方注入（单测可钉死）。
    public static func delay(attempt: Int, random01: Double) -> Double {
        let r = min(1.0, max(0.0, random01))
        return ceiling(attempt: attempt) * r
    }
}

/// 每会话水位：最后已见事件 seq + 该会话自己的 replay epoch。
public struct GatewayWatermark: Codable, Equatable, Sendable {
    public var seq: Int
    public var epoch: String
    public init(seq: Int, epoch: String) {
        self.seq = seq
        self.epoch = epoch
    }
}

/// 水位账：hello 时整本上报（上游上限 256 会话），
/// 超限淘汰最久未更新者。落盘由 App 层负责（JSON 编解码本结构）。
public struct GatewayWatermarkBook: Codable, Equatable, Sendable {
    public static let maxSessions = 256
    public private(set) var marks: [String: GatewayWatermark] = [:]
    /// 更新顺序（旧→新），淘汰与上报截断都按它。
    public private(set) var order: [String] = []

    public init() {}

    public mutating func record(sessionID: String, seq: Int, epoch: String) {
        guard !sessionID.isEmpty, seq >= 0 else { return }
        if let existing = marks[sessionID],
           existing.epoch == epoch, seq <= existing.seq {
            return // 同纪元只进不退，迟到帧不回拨水位
        }
        marks[sessionID] = GatewayWatermark(seq: seq, epoch: epoch)
        order.removeAll { $0 == sessionID }
        order.append(sessionID)
        while order.count > Self.maxSessions {
            let evicted = order.removeFirst()
            marks[evicted] = nil
        }
    }

    public mutating func drop(sessionID: String) {
        marks[sessionID] = nil
        order.removeAll { $0 == sessionID }
    }

    /// HQ cursorBudget：hello 只报最近活跃 8 个游标
    /// （旧口径 256 全量上报＋串行补帧挡发送门）。
    /// 账本本体仍留 maxSessions，截断只在上报面。
    public static let helloCursorBudget = 8
    private var helloSessionIDs: [String] {
        Array(order.suffix(Self.helloCursorBudget))
    }

    /// hello 上报形态：watermarks + session_epochs 两张表。
    public var helloWatermarks: [String: Int] {
        Dictionary(uniqueKeysWithValues: helloSessionIDs.compactMap {
            id in marks[id].map { (id, $0.seq) }
        })
    }

    public var helloEpochs: [String: String] {
        Dictionary(uniqueKeysWithValues: helloSessionIDs.compactMap {
            id in
            guard let mark = marks[id], !mark.epoch.isEmpty
            else { return nil }
            return (id, mark.epoch)
        })
    }
}

/// 网络路径变化四分类（抄 HQ PathWatcher/PathChange）：
/// lost 关 socket 停拨、restored 强制重拨、replaced
/// 接口全换立即换拨、verify 保留部分接口 ping 验活。
/// 接口集用实际在用接口类型（usesInterfaceType），
/// 不是 availableInterfaces 全集。
public enum GatewayPathChange: Equatable, Sendable {
    case lost
    case restored
    case replaced
    case verify
    case none

    public static func classify(
        wasSatisfied: Bool?, nowSatisfied: Bool,
        oldInterfaces: Set<String>, newInterfaces: Set<String>
    ) -> GatewayPathChange {
        // The socket starts optimistically. A cold start in airplane mode
        // needs the same parking signal as a network loss after launch.
        guard let wasSatisfied else { return nowSatisfied ? .none : .lost }
        if !nowSatisfied {
            return wasSatisfied ? .lost : .none
        }
        if !wasSatisfied { return .restored }
        if oldInterfaces == newInterfaces { return .none }
        // 旧接口一个不剩＝全换；还保留一部分（如
        // VPN 叠加）只验活不杀健康连接。
        return oldInterfaces.isDisjoint(with: newInterfaces)
            ? .replaced : .verify
    }
}

/// 入站判死（照 HQ 放宽，2026-12-13 七件之1）：
/// 入站静默满 45 秒且心跳连 miss 3 次才判死——
/// 单 miss（空闲 ping 无 pong、路径 verify 失败、
/// 回前台验活失败）一律不杀 socket，后续任一入站
/// 帧或 pong 到达即清零 miss 计数。旧口径（空闲
/// 静默 20 秒 ping、单 miss 判死）整删。
public struct GatewayLivenessTracker: Equatable, Sendable {
    /// 入站静默判死门槛（HQ 静默 45s 判死）。
    public static let silenceDeathSeconds = 45.0
    /// 连 miss 判死门槛：流式/空闲心跳同口径。
    public static let maxConsecutiveMisses = 3
    /// 流式生成中静默多久发 ping（HQ 5s）。
    public static let streamingPingSilenceSeconds = 5.0
    /// 空闲静默多久发 ping（HQ 心跳间隔 15s）。
    public static let idlePingSilenceSeconds = 15.0
    /// pong 等待上限（HQ 流式 7s，空闲同口径）。
    public static let pongTimeoutSeconds = 7.0

    public private(set) var consecutiveMisses = 0

    public init() {}

    /// 任一入站帧到达：清零 miss 计数（静默时钟
    /// 由调用方 lastInboundAt 同步刷新）。
    public mutating func noteInboundFrame() {
        consecutiveMisses = 0
    }

    /// pong 到达同入站帧：清零 miss 计数。
    public mutating func notePong() {
        consecutiveMisses = 0
    }

    /// 记一次 miss，返回是否已判死。静默未满
    /// 45 秒或连 miss 未满 3 次都不判死。
    @discardableResult
    public mutating func noteMiss(silenceSeconds: Double) -> Bool {
        consecutiveMisses += 1
        return isDead(silenceSeconds: silenceSeconds)
    }

    public func isDead(silenceSeconds: Double) -> Bool {
        silenceSeconds >= Self.silenceDeathSeconds
            && consecutiveMisses >= Self.maxConsecutiveMisses
    }

    /// 当前静默是否该发 ping 探活。
    public static func shouldPing(
        silenceSeconds: Double, streaming: Bool
    ) -> Bool {
        silenceSeconds >= (streaming
            ? streamingPingSilenceSeconds
            : idlePingSilenceSeconds)
    }

    /// 下一次 ping 到期还差几秒（照 HQ 精确到期定时，
    /// 删 5s 轮询环）：已到期返回 0。
    public static func nextPingDelay(
        silenceSeconds: Double, streaming: Bool
    ) -> Double {
        max(0, (streaming
            ? streamingPingSilenceSeconds
            : idlePingSilenceSeconds) - silenceSeconds)
    }
}

/// 路径变化触发重连防抖（2026-12-13 七件之2）：
/// restored/replaced/verify 无 socket 三类路径
/// 重连触发 15 秒至多一次，窗内多次合并——首个
/// 立即触发，其余由调用方合并成窗末一次尾触发
/// （nextAdmissibleAt），不许丢弃到停泊死等。
/// 旧口径（仅 restored 防抖且 wasOffline 绕过、
/// replaced 无防抖）整删。
public struct GatewayPathRedialGate: Equatable, Sendable {
    public static let windowSeconds = 15.0

    public private(set) var lastRedialAt: Date?

    public init() {}

    /// 窗末时刻（尾触发排期用）；无在窗触发为 nil。
    public var nextAdmissibleAt: Date? {
        lastRedialAt?.addingTimeInterval(Self.windowSeconds)
    }

    /// 申请一次路径重连触发：窗外放行并记账，
    /// 窗内拒绝（调用方合并尾触发）。
    @discardableResult
    public mutating func admit(now: Date) -> Bool {
        if let last = lastRedialAt,
           now.timeIntervalSince(last) < Self.windowSeconds {
            return false
        }
        lastRedialAt = now
        return true
    }

    public mutating func reset() {
        lastRedialAt = nil
    }
}

/// 就绪门拆分（2026-12-13 七件之3，照 HQ）：
/// gateway.ready 帧到即 publish 就绪（hello 帧
/// 已先行发出保首请求序），不等 hello 应答全套；
/// hello 超时/失败只在同 socket 上重试、耗尽降级
/// （回放转快照对账），绝不关连接。旧口径
/// （hello 应答才 publish、10 秒硬超时杀 socket
/// 进重连梯）整删。
public enum GatewayHelloPolicy {
    /// 单次 hello 应答等待上限（HQ 10s）。
    public static let resultTimeoutSeconds = 10.0
    /// 同 socket hello 总尝试数（首发 + 重试）。
    public static let maxAttempts = 3

    /// 第 attempt 次（1 起）失败后是否还重试。
    public static func shouldRetry(afterAttempt attempt: Int) -> Bool {
        attempt >= 1 && attempt < maxAttempts
    }

    /// 第 attempt 次失败后的重试间隔。
    public static func retryDelaySeconds(afterAttempt attempt: Int) -> Double {
        switch attempt {
        case 1: return 2
        default: return 5
        }
    }
}

// MARK: - 帧解析

/// gateway.ready 首帧（零期实抓：method=event，
/// params.type=gateway.ready，params.payload 带
/// session_authority/resumed_handshake/replay_epoch）。
public struct GatewayReadyFrame: Equatable, Sendable {
    public var sessionAuthority: Bool
    public var resumedHandshake: Bool
    public var changeEvents: Bool
    public var replayEpoch: String

    public static func parse(_ data: Data) -> GatewayReadyFrame? {
        guard let root = gatewayJSONObject(data),
              root["method"] as? String == "event",
              let params = root["params"] as? [String: Any],
              params["type"] as? String == "gateway.ready",
              let payload = params["payload"] as? [String: Any]
        else { return nil }
        return GatewayReadyFrame(
            sessionAuthority: payload["session_authority"] as? Bool ?? false,
            resumedHandshake: payload["resumed_handshake"] as? Bool ?? false,
            changeEvents: payload["change_events"] as? Bool ?? false,
            replayEpoch: payload["replay_epoch"] as? String ?? ""
        )
    }
}

/// 一条回放/直播事件的信封（CanonicalReplayEvent 形：
/// type/session_id/seq/replay_epoch/payload）。
public struct GatewaySessionEvent: Equatable, Sendable {
    public var type: String
    public var sessionID: String
    public var seq: Int
    public var epoch: String
    /// 原始事件帧（{method:event,params:…} JSON）：
    /// 补帧与直播同入口应用正文/任务 ID，应用成功
    /// 后才记水位。旧形态只留信封丢 payload，
    /// 断线补回的回复进不了聊天页（先生核验①）。
    public var frameData: Data?

    public init(type: String, sessionID: String, seq: Int, epoch: String,
                frameData: Data? = nil) {
        self.type = type
        self.sessionID = sessionID
        self.seq = seq
        self.epoch = epoch
        self.frameData = frameData
    }

    /// 直播帧：method=event，params 带 type/session_id/seq
    /// （上游 _event_frame + _stamp_event）。无 seq 的
    /// 全局广播（sessions.changed 等）返回 nil，不进水位。
    public static func parseLiveFrame(_ data: Data) -> GatewaySessionEvent? {
        guard let root = gatewayJSONObject(data) else { return nil }
        return parseLiveFrame(root: root, data: data)
    }

    /// 复用收包时解码的信封。data 必须是同一帧的原始字节，留给下游读取完整载荷。
    public static func parseLiveFrame(root: [String: Any], data: Data) -> GatewaySessionEvent? {
        guard root["method"] as? String == "event",
              let params = root["params"] as? [String: Any],
              let type = params["type"] as? String,
              let sessionID = params["session_id"] as? String,
              !sessionID.isEmpty,
              let seq = (params["seq"] as? NSNumber)?.intValue
        else { return nil }
        return GatewaySessionEvent(
            type: type,
            sessionID: sessionID,
            seq: seq,
            epoch: params["replay_epoch"] as? String ?? "",
            frameData: data
        )
    }

    public static func parse(_ dict: [String: Any]) -> GatewaySessionEvent? {
        guard let type = dict["type"] as? String,
              let sessionID = dict["session_id"] as? String,
              let seq = (dict["seq"] as? NSNumber)?.intValue
        else { return nil }
        // 回放条目即直播 params 本体：重组同形帧，
        // payload/admission_id 原样带回同入口。
        let frame: [String: Any] = ["method": "event", "params": dict]
        return GatewaySessionEvent(
            type: type,
            sessionID: sessionID,
            seq: seq,
            epoch: dict["replay_epoch"] as? String ?? "",
            frameData: try? JSONSerialization.data(
                withJSONObject: frame)
        )
    }
}

/// hello 里每会话的回放窗（SessionReplaySnapshot =
/// CanonicalEventsResult + session_id + error）。
public struct GatewayReplayWindow: Equatable, Sendable {
    public var sessionID: String
    public var events: [GatewaySessionEvent]
    public var latestSeq: Int
    public var epoch: String
    public var truncated: Bool
    public var snapshotRequired: Bool
    /// not_found / permission_denied / profile_mismatch / invalid_params
    public var error: String?

    public init(
        sessionID: String,
        events: [GatewaySessionEvent] = [],
        latestSeq: Int = 0,
        epoch: String = "",
        truncated: Bool = false,
        snapshotRequired: Bool = false,
        error: String? = nil
    ) {
        self.sessionID = sessionID
        self.events = events
        self.latestSeq = latestSeq
        self.epoch = epoch
        self.truncated = truncated
        self.snapshotRequired = snapshotRequired
        self.error = error
    }
}

/// client.hello 回帧（SessionResumedResult）。
public struct GatewayHelloResult: Equatable, Sendable {
    public var serverRequests: [String]
    public var canonicalClarifyBatch: Bool
    public var deviceBridge: Bool
    public var clientActivity: Bool
    public var windows: [GatewayReplayWindow]
    public var openRequestIDs: [String]
    public var openRequests: [GatewayOpenRequest]? = nil

    public static func parse(result: [String: Any]) -> GatewayHelloResult? {
        guard let caps = result["capabilities_result"] as? [String: Any]
        else { return nil }
        var windows: [GatewayReplayWindow] = []
        for raw in result["per_session_replay"] as? [[String: Any]] ?? [] {
            guard let sessionID = raw["session_id"] as? String else { continue }
            let events = (raw["events"] as? [[String: Any]] ?? [])
                .compactMap(GatewaySessionEvent.parse)
            windows.append(GatewayReplayWindow(
                sessionID: sessionID,
                events: events,
                latestSeq: (raw["latest_seq"] as? NSNumber)?.intValue ?? 0,
                epoch: raw["replay_epoch"] as? String ?? (raw["epoch"] as? String ?? ""),
                truncated: raw["truncated"] as? Bool ?? false,
                snapshotRequired: raw["snapshot_required"] as? Bool ?? false,
                error: raw["error"] as? String
            ))
        }
        let openIDs = (result["open_requests"] as? [[String: Any]] ?? [])
            .compactMap { $0["id"] as? String }
        return GatewayHelloResult(
            serverRequests: caps["server_requests"] as? [String] ?? [],
            canonicalClarifyBatch: caps["canonical_clarify_batch"] as? Bool ?? false,
            deviceBridge: caps["device_bridge"] as? Bool ?? false,
            clientActivity: caps["client_activity"] as? Bool ?? false,
            windows: windows,
            openRequestIDs: openIDs,
            openRequests: (result["open_requests"] as? [[String: Any]])?.compactMap(GatewayOpenRequest.parse)
        )
    }
}

/// 回放窗判定（一期验收三场景 + 纪元/错误分流）。
public enum GatewayReplayDecision: Equatable, Sendable {
    /// 补帧成功：按 seq 升序、已去重且都大于旧水位的事件；
    /// newWatermark 推进到窗内最大 seq（无事件则保持）。
    case applied(events: [GatewaySessionEvent], newWatermark: Int)
    /// 窗口首帧 seq > 水位+1：中间缺帧，须再发
    /// session.events.since 从水位补（gap repair），
    /// 本窗事件先不落水位以免把缺口盖住。
    case gapRepair(fromSeq: Int, firstSeenSeq: Int)
    /// truncated / snapshot_required / epoch 变更：
    /// 回放不可信，转快照（历史重读）并以 latestSeq 重置水位。
    case snapshotRequired(resetWatermark: Int, epoch: String)
    /// 会话已不存在：删水位，下次 hello 不再上报。
    case dropCursor
    /// 权限/profile 等暂时性拒绝：保水位，下次重连再问。
    case keepCursor(reason: String)
}

public enum GatewayReplayEvaluator {
    public static func evaluate(
        window: GatewayReplayWindow,
        watermark: GatewayWatermark?
    ) -> GatewayReplayDecision {
        if let error = window.error {
            return error == "not_found"
                ? .dropCursor
                : .keepCursor(reason: error)
        }
        let heldSeq = watermark?.seq ?? 0
        let heldEpoch = watermark?.epoch ?? ""
        let changedEpoch = !heldEpoch.isEmpty && !window.epoch.isEmpty
            && heldEpoch != window.epoch
        if window.truncated || window.snapshotRequired || changedEpoch {
            // 新 epoch 中的序号可以从 1 重新开始。
            return .snapshotRequired(
                resetWatermark: changedEpoch ? window.latestSeq : max(window.latestSeq, heldSeq),
                epoch: window.epoch
            )
        }
        // 去重 + 只收水位之后 + 升序
        var seen = Set<Int>()
        var fresh: [GatewaySessionEvent] = []
        for event in window.events.sorted(by: { $0.seq < $1.seq })
        where event.seq > heldSeq && !seen.contains(event.seq) {
            seen.insert(event.seq)
            fresh.append(event)
        }
        if let first = fresh.first, first.seq > heldSeq + 1 {
            return .gapRepair(fromSeq: heldSeq, firstSeenSeq: first.seq)
        }
        // 连续性：fresh 内部出现跳号同样是缺口
        var expected = heldSeq + 1
        for event in fresh {
            if event.seq != expected {
                return .gapRepair(fromSeq: heldSeq, firstSeenSeq: event.seq)
            }
            expected += 1
        }
        return .applied(
            events: fresh,
            newWatermark: fresh.last?.seq ?? heldSeq
        )
    }
}

// MARK: - sessions.changed

/// sessions.changed 广播（SessionsChangedPayload）：
/// per-profile 单调 seq + broadcast_id 去重（同一帧经
/// 多 socket 到达只处理一次）。
public struct GatewaySessionsChanged: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public var profile: String
        public var seq: Int
        public var sessionIDs: [String]
        public var deletedIDs: [String]
        public var fullRefresh: Bool
    }

    public var changes: [Change]
    public var fullRefresh: Bool
    public var broadcastID: String?

    public static func parse(_ data: Data) -> GatewaySessionsChanged? {
        guard let root = gatewayJSONObject(data) else { return nil }
        return parse(root: root)
    }

    public static func parse(root: [String: Any]) -> GatewaySessionsChanged? {
        guard root["method"] as? String == "event",
              let params = root["params"] as? [String: Any],
              params["type"] as? String == "sessions.changed"
        else { return nil }
        let payload = params["payload"] as? [String: Any] ?? [:]
        var changes: [Change] = []
        for raw in payload["changes"] as? [[String: Any]] ?? [] {
            changes.append(Change(
                profile: raw["profile"] as? String ?? "",
                seq: (raw["seq"] as? NSNumber)?.intValue ?? 0,
                sessionIDs: raw["session_ids"] as? [String] ?? [],
                deletedIDs: raw["deleted_ids"] as? [String] ?? [],
                fullRefresh: raw["full_refresh"] as? Bool ?? false
            ))
        }
        // legacy 空 {} = 全量刷新
        let full = (payload["full_refresh"] as? Bool ?? false)
            || changes.isEmpty
        return GatewaySessionsChanged(
            changes: changes,
            fullRefresh: full,
            broadcastID: payload["broadcast_id"] as? String
        )
    }
}

/// sessions.changed 消费判定：去重后给出要同步的会话集，
/// 替代轮询哨兵——没变化就不拉名单。
public struct GatewaySessionsChangedGate: Sendable {
    public private(set) var lastSeqByProfile: [String: Int] = [:]
    private var seenBroadcastIDs: [String] = []
    private static let broadcastMemory = 128

    public init() {}

    public enum Verdict: Equatable, Sendable {
        case duplicate
        case sync(sessionIDs: [String], deletedIDs: [String], fullRefresh: Bool)
    }

    public mutating func admit(_ frame: GatewaySessionsChanged) -> Verdict {
        if let bid = frame.broadcastID {
            if seenBroadcastIDs.contains(bid) { return .duplicate }
            seenBroadcastIDs.append(bid)
            if seenBroadcastIDs.count > Self.broadcastMemory {
                seenBroadcastIDs.removeFirst(
                    seenBroadcastIDs.count - Self.broadcastMemory
                )
            }
        }
        var sessionIDs: [String] = []
        var deletedIDs: [String] = []
        var anyFresh = frame.fullRefresh && frame.changes.isEmpty
        for change in frame.changes {
            let last = lastSeqByProfile[change.profile] ?? 0
            guard change.seq > last else { continue }
            lastSeqByProfile[change.profile] = change.seq
            anyFresh = true
            sessionIDs.append(contentsOf: change.sessionIDs)
            deletedIDs.append(contentsOf: change.deletedIDs)
            if change.fullRefresh {
                return .sync(
                    sessionIDs: sessionIDs,
                    deletedIDs: deletedIDs,
                    fullRefresh: true
                )
            }
        }
        guard anyFresh else { return .duplicate }
        return .sync(
            sessionIDs: sessionIDs,
            deletedIDs: deletedIDs,
            fullRefresh: frame.fullRefresh
        )
    }
}

// MARK: - 恢复三段夹逼（学 bighelp +Recovery）

/// 断线/回前台恢复计划：①events.since 补帧 →
/// ②activate 快照（历史重读，历史为准）→
/// ③尾部 events.since 收口快照期间新到的帧。
/// 每段结果喂回计划器决定下一步，不许跳段、不许无限重试。
public struct GatewayRecoveryPlan: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case replaySince
        case activateSnapshot
        case tailSince
        case done
        case failed(reason: String)
    }

    public private(set) var stage: Stage = .replaySince
    /// 探活有界重连：整轮恢复最多重走这么多次。
    public static let maxAttempts = 3
    public private(set) var attempts = 0

    public init() {}

    /// ①补帧判定回来：applied 直接收尾部确认；
    /// gap/truncated 必须进快照段。
    public mutating func replayFinished(_ decision: GatewayReplayDecision) {
        switch decision {
        case .applied:
            stage = .tailSince
        case .gapRepair, .snapshotRequired:
            stage = .activateSnapshot
        case .dropCursor:
            stage = .done
        case .keepCursor(let reason):
            stage = .failed(reason: reason)
        }
    }

    public mutating func snapshotFinished(ok: Bool) {
        stage = ok ? .tailSince : .failed(reason: "snapshot")
    }

    public mutating func tailFinished(_ decision: GatewayReplayDecision) {
        switch decision {
        case .applied, .dropCursor:
            stage = .done
        case .gapRepair, .snapshotRequired:
            // 尾部仍缺口：整轮重走（有界），不原地死等
            attempts += 1
            stage = attempts >= Self.maxAttempts
                ? .failed(reason: "gap-unclosed")
                : .replaySince
        case .keepCursor(let reason):
            stage = .failed(reason: reason)
        }
    }
}

// MARK: - 后台 grace

/// 切后台策略（学 bighelp BACKGROUND_CHAT_CONTINUITY）：
/// 立即 flush 落盘 + 25 秒 grace 内保连接，超 grace 断开；
/// 回前台重挂重读、历史为准。
public enum GatewayBackgroundPolicy {
    public static let graceSeconds: TimeInterval = 25
    public static let retryBannerDelay: TimeInterval = 4

    /// 只在确实进入后台之后消费一次。权限弹窗、控制中心和重复的 active 不刷新整页。
    public struct ReturnGate: Sendable {
        public private(set) var backgrounded = false
        public init() {}
        public mutating func enterBackground() { backgrounded = true }
        public mutating func takeReturn() -> Bool {
            defer { backgrounded = false }
            return backgrounded
        }
    }

    public static func connectionIsAlive(pong: Bool, before: Date?, after: Date?) -> Bool {
        pong || (after != nil && after != before)
    }

    public enum Action: Equatable, Sendable {
        case flushAndHoldConnection
        case disconnect
        case reconnectAndReread
    }

    public static func onEnterBackground() -> Action {
        .flushAndHoldConnection
    }

    public static func onGraceExpired(stillBackground: Bool) -> Action? {
        stillBackground ? .disconnect : nil
    }

    public static func onEnterForeground() -> Action {
        .reconnectAndReread
    }
}

// MARK: - 握手帧拼装

/// 收到 Session Authority 的 gateway.ready 后，首个请求必须是
/// client.hello。能力声明和回放水位随同一请求提交；hello 帧
/// 发出即 publish 就绪，不等应答（GatewayHelloPolicy）。
public enum GatewayHandshake {
    public static func capabilitiesParams(
        appVersion: String
    ) -> [String: Any] {
        [
            "server_requests": true,
            "client": [
                "name": "oneday",
                "version": appVersion,
                "kind": "mobile",
            ],
        ]
    }

    /// 每次连接（每次拨号）铸一个唯一实例 ID：进
    /// hello 帧与本地日志，风暴时按 ID 数清到底起了
    /// 几条连接、每条死于哪个触发点。不复用、不落盘。
    public static func newConnectionInstanceID() -> String {
        UUID().uuidString
    }

    public static func helloParams(
        appVersion: String,
        book: GatewayWatermarkBook,
        replayEpoch: String,
        connectionInstanceID: String = ""
    ) -> [String: Any] {
        var params: [String: Any] = [
            "capabilities": capabilitiesParams(appVersion: appVersion),
            "watermarks": book.helloWatermarks,
            "session_epochs": book.helloEpochs,
        ]
        if !replayEpoch.isEmpty {
            params["replay_epoch"] = replayEpoch
        }
        // 实例 ID 随 hello 帧上行：服务端日志与本地
        // 关闭记录同 ID 对账，定位重连风暴的源头连接。
        if !connectionInstanceID.isEmpty {
            params["connection_instance_id"] = connectionInstanceID
        }
        return params
    }

    /// 出帧一律 JSON 文本：官方 gateway 只收文本帧，
    /// 二进制帧（.data）会让服务端 receive_text 崩
    /// KeyError:'text' 静默关连接（2026-12-12 真机
    /// 故障实锤）。返回 String 从类型上杜绝再发
    /// 二进制帧，调用方只能 send(.string(frame))。
    public static func requestFrame(
        id: Int,
        method: String,
        params: [String: Any]
    ) -> String? {
        let frame: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: frame) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// events.since 补帧请求（gap repair / 恢复①③段）。
    public static func eventsSinceParams(
        sessionID: String,
        lastSequence: Int,
        epoch: String
    ) -> [String: Any] {
        var params: [String: Any] = [
            "session_id": sessionID,
            "last_sequence": lastSequence,
            "last_seen": lastSequence,
        ]
        if !epoch.isEmpty {
            params["replay_epoch"] = epoch
        }
        return params
    }
}

// MARK: - 连接可观测性（关闭/重连记录）

/// 谁触发了关闭或重连。关闭侧与重连侧共用一张表，
/// 日志里 trigger 一眼分清风暴源（路径抖动/心跳判死/
/// 回前台/显式停机……），不许再靠猜。
public enum GatewayConnectionTrigger: String, Equatable, Sendable {
    // 关闭触发
    case explicitStop          // stop()（含切号/登出）
    case pathLost              // 网络路径丢失
    case pathReplaced          // 网络路径全换
    case backgroundPause       // 后台 grace 到期休眠
    case frozenDial            // 拨号冻结超 40 秒被放弃
    case verifyFailed          // 路径/回前台验活 ping 失败
    case heartbeatStreamingDead // 流式静默 3 miss 判死
    case heartbeatIdleDead     // 空闲静默 ping 无 pong 判死
    case readyTimeout          // 首帧 gateway.ready 超时
    case receiveTimeout        // 有界收帧超时 cancel
    case connectEnded          // connectOnce 收尾 defer
    case peerOrTransportClose  // 对端 close 帧/传输层断开（泵退出）
    case replayOverBudget      // 停车帧超预算丢 socket 重回放（照 HQ）
    // 重连触发
    case reconnectNow          // 显式立即重拨
    case pathRestored          // 网络路径恢复
    case pathVerify            // 路径 verify 时无活连接
    case pathDeferredRedial    // 防抖窗末尾触发换拨/重拨
    case enterForeground       // 回前台重拨
    case callerWantsSocket     // 有调用方在等 socket 提前拨
    case runLoopBackoff        // 退避梯到点自动重拨
}

/// 一条连接事件记录：实例 ID＋（关闭时）closeCode＋
/// 触发点。closeCode 为 nil 表示本地 cancel 时对端
/// 尚未发 close 帧（URLSession closeCode=.invalid）。
public struct GatewayConnectionRecord: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case close
        case reconnect
    }

    public let kind: Kind
    public let instanceID: String
    public let closeCode: Int?
    public let trigger: GatewayConnectionTrigger
    public let at: Date

    public init(
        kind: Kind, instanceID: String, closeCode: Int?,
        trigger: GatewayConnectionTrigger, at: Date = Date()
    ) {
        self.kind = kind
        self.instanceID = instanceID
        self.closeCode = closeCode
        self.trigger = trigger
        self.at = at
    }

    /// 日志单行口径（os.Logger 与诊断面共用）：
    /// gateway.close instance=<id> code=<1001|none> trigger=<...>
    public var logLine: String {
        let code = closeCode.map(String.init) ?? "none"
        return "gateway.\(kind.rawValue) instance=\(instanceID) "
            + "code=\(code) trigger=\(trigger.rawValue)"
    }
}

/// 连接记录簿：只留最近 cap 条；同一实例的关闭只记
/// 第一笔（根因触发点），后续收尾 cancel（connectOnce
/// defer、stop 补刀）不许覆盖根因。重连记录不去重。
public struct GatewayConnectionRecordBook: Equatable, Sendable {
    public static let cap = 20
    public private(set) var records: [GatewayConnectionRecord] = []

    public init() {}

    public var lastClose: GatewayConnectionRecord? {
        records.last { $0.kind == .close }
    }

    /// 返回是否真记下了（同实例重复关闭返回 false；
    /// 但后到记录带 closeCode 而首笔没有时回填
    /// code、保留首笔触发点——本地判死 cancel 在先、
    /// 对端 close 帧在后，两半证据拼成一条）。
    @discardableResult
    public mutating func append(_ record: GatewayConnectionRecord) -> Bool {
        if record.kind == .close,
           let index = records.firstIndex(where: {
               $0.kind == .close && $0.instanceID == record.instanceID
           }) {
            if records[index].closeCode == nil, record.closeCode != nil {
                let first = records[index]
                records[index] = GatewayConnectionRecord(
                    kind: .close, instanceID: first.instanceID,
                    closeCode: record.closeCode,
                    trigger: first.trigger, at: first.at)
                return true
            }
            return false
        }
        records.append(record)
        if records.count > Self.cap {
            records.removeFirst(records.count - Self.cap)
        }
        return true
    }
}

// MARK: - 内部小工具

func gatewayJSONObject(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}
