import Foundation

// MARK: - WS 连接层 + 增量同步 + 恢复/staged 纯逻辑（一期第 3/4/6 条）
//
// 依据：上游 canonical authority 契约（client.capabilities / client.hello /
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
    /// HQ minRedialSeconds：上次拨号失败后至少隔
    /// 1 秒再拨，防忙屏/风暴打爆票据口。
    public static let minRedialSeconds = 1.0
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
        guard let wasSatisfied else { return .none }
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
        guard let root = gatewayJSONObject(data),
              root["method"] as? String == "event",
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
            openRequestIDs: openIDs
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
        if window.truncated || window.snapshotRequired
            || (!heldEpoch.isEmpty && !window.epoch.isEmpty
                && heldEpoch != window.epoch) {
            return .snapshotRequired(
                resetWatermark: max(window.latestSeq, heldSeq),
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
        guard let root = gatewayJSONObject(data),
              root["method"] as? String == "event",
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

// MARK: - staged 呈现与后台 grace

/// stagedSends 策略（呈现学 bighelp，持久化用现发件箱）：
/// 未就绪时排队显示 Sending…；25 秒宽限内就绪则按序 drain；
/// 超时整批退回输入框（不丢字、不自动重发）。
public enum GatewayStagedPolicy {
    public static let graceSeconds: TimeInterval = 25

    public struct Entry: Equatable, Sendable {
        public var id: String
        public var text: String
        public var stagedAt: Date
        public init(id: String, text: String, stagedAt: Date) {
            self.id = id
            self.text = text
            self.stagedAt = stagedAt
        }
    }

    public enum Verdict: Equatable, Sendable {
        case drain(ids: [String])
        case keepWaiting
        /// 整批退回：文本按序拼回输入框（空行分隔）。
        case returnToComposer(ids: [String], text: String)
    }

    public static func evaluate(
        entries: [Entry],
        ready: Bool,
        now: Date
    ) -> Verdict {
        guard !entries.isEmpty else { return .keepWaiting }
        if ready {
            return .drain(ids: entries.map(\.id))
        }
        guard let oldest = entries.map(\.stagedAt).min(),
              now.timeIntervalSince(oldest) >= graceSeconds
        else { return .keepWaiting }
        return .returnToComposer(
            ids: entries.map(\.id),
            text: entries.map(\.text).joined(separator: "\n\n")
        )
    }
}

/// 切后台策略（学 bighelp BACKGROUND_CHAT_CONTINUITY）：
/// 立即 flush 落盘 + 25 秒 grace 内保连接，超 grace 断开；
/// 回前台重挂重读、历史为准。
public enum GatewayBackgroundPolicy {
    public static let graceSeconds: TimeInterval = 25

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

/// 每 socket 必发两帧（流水线连发、只等 hello 回帧）：
/// ①client.capabilities——不发则 approval/clarify 等
/// server→client 请求被服务端 fail-fast（官方 breaking）；
/// ②client.hello——能力+水位单往返，拿回放窗与
/// open_requests。hello 被拒（-32601，无 authority 的
/// 旧后端）时同 socket 已有 capabilities，不重拨。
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

    public static func helloParams(
        appVersion: String,
        book: GatewayWatermarkBook,
        replayEpoch: String
    ) -> [String: Any] {
        var params: [String: Any] = [
            "capabilities": capabilitiesParams(appVersion: appVersion),
            "watermarks": book.helloWatermarks,
            "session_epochs": book.helloEpochs,
        ]
        if !replayEpoch.isEmpty {
            params["replay_epoch"] = replayEpoch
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

// MARK: - 内部小工具

func gatewayJSONObject(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}
