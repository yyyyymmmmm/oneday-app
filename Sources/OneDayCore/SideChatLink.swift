import Foundation

/// 旁聊真会话链接状态机（0.21.0，用户 2026-11-10
/// 00:07 点选「给旁聊建真会话，标题根治」）。
///
/// 背景（§47.3 坐实）：App 内新建旁聊此前走无状态
/// 重放发送（/v1/chat/completions 不带会话 id）、永
/// 不建服务端会话——服务端两段式 AI 标题（derived
/// →llm）无从回流，抽屉标题永远停在首消息派生值；
/// 切后台恢复也只能走「删半截重发」分支。本包把旁
/// 聊升为真服务端会话：发送前先建会话（POST /api/
/// sessions＋模型锁 require_model_lock，模型＝建时
/// 胶囊所选，研究档实测链背书），落 ChatThread.
/// serverSessionID 后转会话模式发送（请求头
/// X-Hermes-Session-Id 续会话、服务端持上下文、客
/// 户端只发本轮新消息）。
///
/// 状态机三相＋一瞬时相：
/// - 未链接（unlinked）：serverSessionID 为 nil 且
///   无失败记录——发送时先尝试链接；
/// - 链接中（linking）：瞬时相，一次发送内的建会
///   话请求在飞（ChatView 任务内持有，不落盘）；
/// - 已链接（linked）：serverSessionID 非 nil——
///   会话模式发送、标题走 DrawerThreadTitle 管线
///   回流、恢复走服务端补齐分支；
/// - 链接失败（linkFailed）：0.27.0 起链接失败＝
///   本轮不发（无头回退整类已删，见 SideChatSend-
///   Plan 注），失败计数与原因落线程留痕并在聊天
///   页/设置页可见，下次发送再试链接。
/// 本文件只管由持久字段（serverSessionID＋失败计
/// 数）派生相位与发送计划的纯判定，网络动作在
/// ChatView/HermesClient。
public enum SideChatLinkPhase: Equatable, Sendable {
    case unlinked
    case linkFailed(attempts: Int)
    case linked(sessionID: String)
}

/// 本轮发送计划（send 起手按绑定定形）：
/// - linkAndSeed：尚无可用绑定（无绑定／绑的是合
///   并桶）——先执行链接建立（建会话或导入种子），
///   成功后本轮转会话模式发出；失败整轮不发、无
///   任何回退形态（0.27.0 串话热修：无头重放回退
///   就此整类删除——它在服务端按对话开头派生合并
///   落库，是主线/旁聊串话的入口，诊断档 main-
///   sidechat-bleed-diagnosis-20261110 判死）；
/// - session：绑定已知——会话模式（仅本轮新消息
///   ＋会话头，服务端持上下文）。
/// §331（根治版包 2）改判：种子位退出发送计划——
/// 自有会话种子未落不再先链接补种，id 已知即会话
/// 模式直发，种子改由后台同步补齐（SessionSeed-
/// Syncer）；0.27.0 的「confirmed && seeded」双位
/// 硬门同批废除（2026-11-18 重装三连的爆炸半径正
/// 是此门：链接侧任一故障＝全部发送功能灭）。
public enum SideChatSendPlan: Equatable, Sendable {
    case linkAndSeed
    case session(sessionID: String)
}

public enum SideChatLink {
    /// 链接路线（内核5期停铸旧 id）：无自有 id 且
    /// 无历史种子＝全新会话，一律 session.create
    /// 服务端铸 canonical id，不许本地铸 oneday-*
    /// 再 import 落行（落行无 binding、首轮只读）。
    /// 有种子（分支克隆/本地历史待落）保留 import
    /// 种子路；已有自有 id 是存量，照旧认链、首轮
    /// 转换层保留至存量转换完成
    public enum LinkRoute: Equatable, Sendable {
        case canonicalCreate
        case importSeed
        case existingOwn
    }

    public static func linkRoute(
        existingID: String?, seedEmpty: Bool
    ) -> LinkRoute {
        if let existingID, isOwnSessionID(existingID) {
            return .existingOwn
        }
        return seedEmpty ? .canonicalCreate : .importSeed
    }

    /// 旁聊服务端会话 id 的 App 生成格式：内核5期
    /// 起只许种子 import 路（分支克隆/本地历史）
    /// 使用，全新空会话走 session.create 停铸
    public static func newSessionID() -> String {
        "oneday-side-\(UUID().uuidString.lowercased())"
    }

    /// 持久字段 → 相位：已链接（id 非空）压过一切
    /// （含历史失败计数——成功即清零是写入侧纪律，
    /// 派生侧再兜一层）；未链接按失败计数分未链接
    /// 与失败留痕两相
    public static func phase(
        serverSessionID: String?, linkFailureCount: Int
    ) -> SideChatLinkPhase {
        if let serverSessionID, !serverSessionID.isEmpty {
            return .linked(sessionID: serverSessionID)
        }
        return linkFailureCount > 0
            ? .linkFailed(attempts: linkFailureCount)
            : .unlinked
    }

    /// 相位转移（链接尝试收尾）：成功恒入已链接；
    /// 失败入失败留痕相、计数在旧值上 +1
    public static func phase(afterAttemptSuccess sessionID: String)
        -> SideChatLinkPhase {
        .linked(sessionID: sessionID)
    }

    public static func phase(afterAttemptFailure previousCount: Int)
        -> SideChatLinkPhase {
        .linkFailed(attempts: failureCount(afterFailure: previousCount))
    }

    public static func failureCount(afterFailure previous: Int) -> Int {
        max(0, previous) + 1
    }

    /// App 自建会话 id 的统一前缀（主线 oneday-
    /// main-<uuid>、旁聊 oneday-side-<uuid>）：删除
    /// 归档闸与「自有会话」判定都只认这个前缀——
    /// 服务端派生会话（api-* 等）一律不是我方资产
    public static let ownSessionPrefix = "oneday-"

    public static func isOwnSessionID(_ id: String) -> Bool {
        id.hasPrefix(ownSessionPrefix)
    }

    /// 测试夹具 / 污染会话 id：曾泄漏进真机主线绑定
    /// （如 sendmech-pin-session），发消息会进假会话
    /// 「落定」却看不见。识别后一律当未绑定、强制重认领。
    public static func isContaminatedSessionID(_ id: String?) -> Bool {
        guard let id else { return false }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("sendmech") { return true }
        if lower.contains(".test") { return true }
        if lower.hasPrefix("test-") || lower.hasSuffix("-test") {
            return true
        }
        return false
    }

    /// 已判死的服务端合并桶（诊断档 2026-11-10：
    /// 无头重放按开头派生合并的落点，主线与同开头
    /// 旁聊共桶）。绑定指向这两条的线程一律按未链
    /// 接处理：发送前解绑、改链自有会话重新种子；
    /// 删除/管理动作对这两条零服务端写（导出留底
    /// 在 oneday-design-review/merge-buckets-export-
    /// 20261110，本体不许动）
    public static let mergeBucketSessionIDs: Set<String> = [
        "api-592647b9ae21ec54",
        "api-e8c923beeaebed9c",
    ]

    public static func isMergeBucket(_ id: String?) -> Bool {
        guard let id else { return false }
        return mergeBucketSessionIDs.contains(id)
    }

    /// 合并桶动作前的二次确认文案（管理页归档/删
    /// 除入口共用）：必须写明牵连主线历史——这两条
    /// 桶里混存着主线在服务端的记录，归档会让它从
    /// 未归档名单消失、删除是物理灭失
    public static let mergeBucketWarning =
        "这条会话是旧发送方式留下的合并记录，里面混存着主线与旁聊的历史。归档或删除它，会连带主线在服务端的记录一并被归档或删除。"

    /// 删除联动归档闸（0.27.0）：删本地线程时只许
    /// 对「本线程自建的 oneday- 会话」发归档 PATCH；
    /// 其余绑定（导入的服务端会话、合并桶、空）一
    /// 律只删本地、服务端零动作——防把共享/他方历
    /// 史误归档（合并桶里混着主线服务端记录）
    public static func mayArchiveOnDelete(sessionID: String?) -> Bool {
        guard let sessionID, !sessionID.isEmpty else { return false }
        return isOwnSessionID(sessionID)
    }

    /// 真删闸（0.50.30，管理收口包件二）：删本地线程
    /// 时只许对「本线程自建的旁聊会话」发围栏 DELETE
    /// 真删服务端本体。比归档闸严两档——删除不可恢
    /// 复：①主线会话本体永不许删（钦定 id 相等、或
    /// oneday-main- 前缀形态，一律拦下）；②合并桶零
    /// 服务端写（桶 id 非 oneday- 前缀、本就被自有闸
    /// 拦下，此处再明示一档）。其余绑定（导入的服务
    /// 端会话、空绑定）只删本地、服务端零动作
    public static func mayHardDeleteOnThreadDelete(
        sessionID: String?, mainSessionID: String?
    ) -> Bool {
        guard let sessionID, !sessionID.isEmpty else { return false }
        guard isOwnSessionID(sessionID) else { return false }
        guard !isMergeBucket(sessionID) else { return false }
        if let mainSessionID, sessionID == mainSessionID {
            return false
        }
        return !sessionID.hasPrefix("oneday-main-")
    }

    /// 抽屉回写闸（§233，轻动作乐观化统一包件六/七）：
    /// 本地线程行上的归档/置顶，只对「线程绑定的就是
    /// 这条服务端会话本体、且不是主线本体、不是合并
    /// 桶」才许回写服务端——与全部对话页同一账，不许
    /// 抽屉一份本地账、服务端一份真账。无绑定/主线/
    /// 合并桶维持本地呈现账（合并桶的服务端归档在管
    /// 理页有带牵连说明的二次确认，抽屉菜单不许绕过；
    /// 主线本体的置顶/归档不从旁聊行发起）
    public static func mayWriteThroughToServer(
        sessionID: String?, mainSessionID: String?
    ) -> Bool {
        guard let sessionID, !sessionID.isEmpty else {
            return false
        }
        guard !isMergeBucket(sessionID) else { return false }
        if let mainSessionID, sessionID == mainSessionID {
            return false
        }
        return !sessionID.hasPrefix("oneday-main-")
    }

    /// 发送计划（§331 再改判）：只看绑定，主线/旁
    /// 聊同口径（主线代入钦定 id）：
    /// - 无绑定或空绑定 → 先链接建立；
    /// - 绑合并桶 → 先链接（解绑重链，桶本体不动）；
    /// - 其余（自有会话种子落没落、导入的服务端会
    ///   话）→ 会话模式直发。
    /// 种子位（serverSeeded）自本版退出签名：它曾是
    /// 「自有会话未种子先补种」的闸，§331 起种子是
    /// 后台同步义务、不是发送前置（见枚举注）。
    /// 失败留痕不改计划：无绑定时下次发送照样先试
    /// 链接建立，失败整轮不发（无回退形态）。
    public static func sendPlan(
        serverSessionID: String?
    ) -> SideChatSendPlan {
        guard let serverSessionID, !serverSessionID.isEmpty else {
            return .linkAndSeed
        }
        // 污染 id 不当真绑定——走链接重认，避免主线
        // 消息灌进测试假会话后「发了就没」
        if isContaminatedSessionID(serverSessionID) {
            return .linkAndSeed
        }
        if isMergeBucket(serverSessionID) { return .linkAndSeed }
        return .session(sessionID: serverSessionID)
    }

    /// 本轮出门载荷：链接完成后的发送恒为会话模式
    /// ——只带尾条（本轮新用户消息，含引用拼装与图
    /// 片 parts 的成品形态由调用方在全量上下文尾条
    /// 上备好）；历史由种子导入承载、不再随发送重
    /// 放（linkAndSeed 是链接前相位，链接收尾后调
    /// 用方以 .session 形态取形，本函数对其同样只
    /// 取尾条，防误把全量重放带上头重演合并）
    public static func payload<Element>(
        plan: SideChatSendPlan, fullContext: [Element]
    ) -> [Element] {
        switch plan {
        case .session, .linkAndSeed:
            return Array(fullContext.suffix(1))
        }
    }

    /// 已链接线程本轮是否需要重锁模型：只对我方链
    /// 接并落锁的线程（linkedModel 有记录）判定——
    /// 记录与当前胶囊不一致才推一次 POST /api/
    /// sessions/{id}/model；导入线程（linkedModel
    /// 为 nil、锁非我方所设）永不代推
    public static func needsModelRelock(
        linkedModel: String?, capsuleModel: String
    ) -> Bool {
        guard let linkedModel else { return false }
        return linkedModel != capsuleModel
    }
}

// MARK: - 种子与请求体（0.27.0，服务端契约实证）
//
// 会话供给统一（2026-11-30）：空/有历史一律
// POST /api/sessions/import（Dashboard cookie）。
// 原因：Hermes 源码 POST /api/sessions 只在网关
// 8642；Dashboard 同路径仅 GET（cookie POST→405）；
// 公网 nginx 精确转发常缺失（Bearer→面板 401）。
// import 是唯一跨部署可靠的「落会话行」写口——
// messages 可空（只落行＋可选 model 锁）。围栏：
// expected_revision 取锚点 runtime_revision（新锚
// 0）；request_id 见 seedRequestID。
// App 入口：HermesSessionProvisioner.ensureSessionRow。

/// 种子一条（导入前的本地条目快照）
public struct SeedEntry: Equatable, Sendable {
    public let role: String
    public let content: String
    /// 条目本地时间（epoch 秒；nil 则导入不带时间
    /// 戳、由服务端落当前时刻）
    public let timestamp: Double?

    public init(role: String, content: String, timestamp: Double? = nil) {
        self.role = role
        self.content = content
        self.timestamp = timestamp
    }
}

extension SideChatLink {
    /// 种子转录过滤：只留 user/assistant 且正文非
    /// 空的条目（工具卡只呈现不进上下文、空条目不
    /// 落服务端），入序不变
    public static func seedTranscript(
        from entries: [SeedEntry]
    ) -> [SeedEntry] {
        entries.filter { entry in
            (entry.role == "user" || entry.role == "assistant")
                && !entry.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
        }
    }

    /// 网关建会话请求体（主线形态）：{id, title}
    public static func createSessionBody(
        id: String?, title: String?
    ) -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        if let id { body["id"] = .string(id) }
        if let title { body["title"] = .string(title) }
        return body
    }

    /// 网关建会话请求体（旁聊形态）：{id, model,
    /// require_model_lock:true}、不带 title（标题由
    /// 服务端两段式自生，0.21.0 口径不变）
    public static func linkedCreateSessionBody(
        id: String, model: String
    ) -> [String: JSONValue] {
        [
            "id": .string(id),
            "model": .string(model),
            "require_model_lock": .bool(true),
        ]
    }

    /// 浏览器模型锁配置（与网关建会话落库同构，
    /// import 透传用）：require_model_lock 落锁时
    /// confirmed=true、provider 空串（逐请求切上游
    /// 走聊天请求体的 provider 字段，与锁分工）
    public static func browserModelLockConfig(
        model: String, updatedAt: Double
    ) -> JSONValue {
        .object([
            "browser_model_lock": .object([
                "provider": .string(""),
                "model": .string(model),
                "model_options": .object([:]),
                "route_source": .string(""),
                "confirmed": .bool(true),
                "updated_at": .number(updatedAt),
            ]),
        ])
    }

    /// import 的单个会话字典：{id, source, title?,
    /// model?, model_config?, messages:[{role,
    /// content, timestamp?}]}
    public static func importSessionBody(
        id: String, title: String?, model: String?,
        messages: [SeedEntry], lockUpdatedAt: Double
    ) -> [String: JSONValue] {
        var session: [String: JSONValue] = [
            "id": .string(id),
            "source": .string("api_server"),
        ]
        if let title { session["title"] = .string(title) }
        if let model {
            session["model"] = .string(model)
            session["model_config"] = browserModelLockConfig(
                model: model, updatedAt: lockUpdatedAt
            )
        }
        session["messages"] = .array(messages.map { entry in
            var message: [String: JSONValue] = [
                "role": .string(entry.role),
                "content": .string(entry.content),
            ]
            if let timestamp = entry.timestamp {
                message["timestamp"] = .number(timestamp)
            }
            return .object(message)
        })
        return session
    }

    /// import 请求体：{request_id, expected_
    /// revision, sessions:[…]}
    public static func importRequestBody(
        requestID: String, expectedRevision: Int,
        sessions: [[String: JSONValue]]
    ) -> [String: JSONValue] {
        [
            "request_id": .string(requestID),
            "expected_revision": .number(Double(expectedRevision)),
            "sessions": .array(sessions.map { .object($0) }),
        ]
    }

    /// 种子摘要（§331）：种子全集的确定性指纹——
    /// FNV-1a 64 位手写实现（不许用 String.hashValue：
    /// 它逐进程随机、同种子跨启动不同值，幂等键就
    /// 废了）。序列化口径：逐条 role␟content␟时间
    /// 戳（秒，缺省空）以 ␞ 分隔、条间 ␝ 分隔，全
    /// 串 UTF-8 逐字节滚动
    public static func seedDigest(
        messages: [SeedEntry]
    ) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func absorb(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash &*= prime
            }
        }
        for entry in messages {
            absorb(entry.role)
            absorb("\u{1F}")
            absorb(entry.content)
            absorb("\u{1F}")
            if let timestamp = entry.timestamp {
                absorb(String(timestamp))
            }
            absorb("\u{1E}")
        }
        return String(hash, radix: 16)
    }

    /// 种子导入的稳定 request_id（§331）：按目标会
    /// 话 id＋种子摘要派生——同一种子（同一线程的同
    /// 一份待导入历史）无论重试多少次恒得同一 id，
    /// 服务端围栏按 id 重放收据、不会二次落种；种
    /// 子内容变了（本地又攒了新历史）摘要随之而变、
    /// 得新 id，不与旧收据相撞
    public static func seedRequestID(
        sessionID: String, messages: [SeedEntry]
    ) -> String {
        "import-\(sessionID)-\(seedDigest(messages: messages))"
    }
}

// MARK: - 当前线程显式解析（0.27.0 硬化）
//
// 旧口径：currentThreadID 失配时静默回落「最近活
// 跃线程」——界面显示与发送落点都可能悄悄换一条
// 线程（诊断档列为必须硬化的口子）。新口径：解析
// 只认 id 精确命中；失配即定位失败、由调用方显式
// 上报，本函数不替任何人挑替补线程。

public enum CurrentThreadResolution {
    public enum EnsureDecision: Equatable, Sendable {
        /// 当前 id 精确命中，用它
        case useExisting
        /// 从未选过线程（currentID 为 nil）：新建是
        /// 正常首启路径、不是失配
        case createFresh
        /// id 已选但线程不存在：定位失败，发送须显
        /// 式报错、不许落到别的线程
        case mismatch
    }

    public static func resolve<ID: Equatable>(
        currentID: ID?, existingIDs: some Collection<ID>
    ) -> ID? {
        guard let currentID, existingIDs.contains(currentID) else {
            return nil
        }
        return currentID
    }

    public static func ensureDecision<ID: Equatable>(
        currentID: ID?, existingIDs: some Collection<ID>
    ) -> EnsureDecision {
        if currentID == nil { return .createFresh }
        return resolve(
            currentID: currentID, existingIDs: existingIDs
        ) != nil ? .useExisting : .mismatch
    }
}
