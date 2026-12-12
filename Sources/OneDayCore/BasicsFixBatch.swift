import CryptoKit
import Foundation

/// §237 基础正解批的 Core 地基：发送状态、待发附件
/// 的持久暂存、服务端历史分页与上传进度聚合。这里
/// 只放可单测的纯逻辑/文件逻辑；网络与 SwiftData
/// 接线在 App 层。
///
/// 成熟做法对照（详见施工报告 §1）：
/// - 待发消息先落本地队列、附件以应用自有文件引用
///   保存，进程重启后按条目 id 重建，而不是把 Data
///   塞进视图内存；
/// - 历史接口用服务端 limit/offset 分页，客户端逐
///   页落盘，不再整表一次性载入；
/// - 上传进度只认 URLSession 实际已发送字节，聚合
///   后单调递增，不用计时器伪造百分比。
public enum ChatSendState: String, Codable, CaseIterable, Equatable, Sendable {
    /// Parked before submission (offline/prepare failure):
    /// durable outbox state, distinct from an in-pump queue.
    case pending
    case queued
    case uploading
    case linking
    case sending
    /// 已受理（发送失败机制包·双轴语义，DESIGN 审
    /// 查 2026-11-24 第四节语义 1）：服务端 202 确
    /// 认收到——提交轴到此为止，但运行轴（生成）
    /// 未落定，条目仍在发件箱语义内（重试记账不
    /// 清、泵车道归账本管辖）。旧口径受理即标
    /// delivered 是死循环的根：delivered 的
    /// remainsInQueue=false 让条目在 run 真终态前
    /// 脱离发件箱，清账按「非发件箱」整批扫，计数
    /// 恒归零。delivered 自此只许运行轴落定成功时
    /// 置位。呈现与 delivered 同（满色、无时钟）：
    /// 已确认收到即发送成功呈现（§426 用户口径不
    /// 变），差别只在记账语义
    case accepted
    case failed
    case delivered

    /// 旧字段兼容读口：新字段缺失时，依次按失败标
    /// 记、待发标记还原。两者都没有即无待发状态。
    public static func restored(
        rawValue: String?, sendFailed: Bool
    ) -> ChatSendState? {
        if let rawValue, let state = ChatSendState(rawValue: rawValue) {
            return state
        }
        if sendFailed { return .failed }
        return nil
    }

    /// Frozen-schema compatibility only (V1-V5 models).
    public static func restored(
        rawValue: String?, sendFailed: Bool, deliveryState: String?
    ) -> ChatSendState? {
        if deliveryState == "pending" { return .pending }
        return restored(rawValue: rawValue, sendFailed: sendFailed)
    }

    /// 进程重启后仍应留在待发队列里的状态。`failed`
    /// 只允许用户点按重发，不自动重发；其余未落定
    /// 状态可由恢复逻辑重新接管。
    public var remainsInQueue: Bool {
        switch self {
        case .pending, .queued, .uploading, .linking, .sending,
             .accepted, .failed:
            return true
        case .delivered:
            return false
        }
    }

    public var mayAutoResume: Bool {
        switch self {
        case .pending, .queued, .uploading, .linking:
            return true
        case .sending, .accepted, .failed, .delivered:
            return false
        }
    }
}

/// 「发送中」标呈现政策（2026-12-12 发送慢专题，
/// 对齐 HQ 两件套）：受理回执即清状态是主清点，
/// 本政策只管标的亮起——pending 满 2 秒宽限才
/// 亮「发送中」（HQ ChatRow sendingDelay=2 +
/// 2.05s 定时复查同口径），正常发送回执先到、
/// 全程看不见；生成信号（思考已起/正文在流）
/// 恒压过发送中，状态再卡文案不许撒谎（首字
/// 即清的呈现兜底，bighelp 无发送中标同向）。
public enum SendingLabelPolicy {
    /// 宽限秒数：未满不亮「发送中」。
    public static let graceSeconds: TimeInterval = 2
    /// 宽限到期复查点（HQ 2.05s 同口径）：到点
    /// 强制重算呈现，仍未受理才亮标。
    public static let wakeSeconds: TimeInterval = 2.05

    /// 「发送中」标此刻是否可见。elapsed 为本次
    /// 投递开始（进入 .sending）起的秒数，恒不
    /// 按条目 createdAt 起算——排队/停泊/重发的
    /// 旧条目不许零宽限（2026-12-12 362 复查）；
    /// 生成信号在场恒不可见（应报思考/回复），
    /// 宽限未满不可见，满宽限且无生成信号才亮。
    public static func showsSendingLabel(
        elapsed: TimeInterval,
        hasGenerationSignal: Bool
    ) -> Bool {
        !hasGenerationSignal && elapsed >= graceSeconds
    }

    /// 共用呈现判定（2026-12-12 362 复查，单口
    /// 径）：纸飞机回执/顶栏/活动行三面同读本函
    /// 数，不许各写一份。queued 报排队中、
    /// uploading 报上传中、linking/pending 报等
    /// 待连接、只有真在投递（.sending）且超宽限
    /// 才报发送中；已受理/已送达/失败/无状态与
    /// 本条生成信号在场恒不报（生成归思考行、
    /// 受理归已送达回执）。elapsed 为当前呈现相
    /// 位已持续秒数（.sending 按本次投递开始、
    /// 其余按本次上屏/起飞起算），宽限未满一律
    /// 不亮，防正常发送闪字。
    public static func presentationLabel(
        state: ChatSendState?,
        elapsed: TimeInterval,
        hasGenerationSignal: Bool
    ) -> String? {
        guard !hasGenerationSignal,
              elapsed >= graceSeconds else { return nil }
        switch state {
        case .queued: return "排队中"
        case .uploading: return "上传中"
        case .linking, .pending: return "等待连接"
        case .sending: return "发送中"
        case .accepted, .delivered, .failed, .none:
            return nil
        }
    }
}

public struct StagedSendPayload: Equatable, Sendable {
    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

public struct StagedSendAttachment: Codable, Equatable, Sendable {
    public let fileName: String
    public let relativePath: String
    public let byteCount: Int

    public let sha256: Data?

    public init(fileName: String, relativePath: String, byteCount: Int, sha256: Data? = nil) {
        self.sha256 = sha256
        self.fileName = fileName
        self.relativePath = relativePath
        self.byteCount = byteCount
    }
}

public enum StagedSendAttachmentStoreError: Error, Equatable, Sendable {
    case missingFile(String)
    case byteCountMismatch(String)
    case digestMismatch(String)
    /// 在飞 stage 超过等待上限仍未落定（2026-12-02
    /// 卡死批）：等待方超时放行、本次按「暂存还没
    /// 好」收尾，磁盘上的在飞写盘不被打断，后续读
    /// 写/下次启动对账照常能读到落定结果
    case stageStillInFlight
}

/// 待发附件持久暂存：每个 ChatEntry 一个目录，文件
/// 本体落 Application Support，manifest.json 最后写
/// 入；重新构造一个 store 实例即可读回，模拟/等价
/// 于进程重启后的重建路径。目录只由条目 id 寻址，
/// 不把用户文件名直接当目录名。
public final class StagedSendAttachmentStore: @unchecked Sendable {
    public let rootURL: URL
    private let fileManager: FileManager

    /// §410：在飞 stage 登记（stageAsync/stageDetached 的
    /// 写盘在后台任务里跑）——loadPayloads/transfer/remove
    /// 动同一条目目录前先等在飞写落定，防读到半写目录或
    /// 与原子换入相撞（旧同步 stage 无此问题：调用线程即
    /// 写者、返回时已落定）。按条目计数，同条目多次 stage
    /// 全部落定才放行
    private let stageFlightCondition = NSCondition()
    private var stageFlightCounts: [UUID: Int] = [:]
    private var pendingWrites: [UUID: DispatchQueue] = [:]

    /// 等在飞 stage 落定的上限秒数（2026-12-02 卡
    /// 死批）：旧口径无超时（见 waitForStageFlight
    /// 注）。2 秒远低于系统终止看门狗的 5 秒预算，
    /// 又远高于本机文件写盘的正常耗时（百 MB 级
    /// 附件落盘也在亚秒级），正常路径行为不变
    public let stageFlightWaitLimit: TimeInterval

    public init(
        rootURL: URL,
        fileManager: FileManager = .default,
        stageFlightWaitLimit: TimeInterval = 2.0
    ) {
        self.rootURL = rootURL
        self.fileManager = fileManager
        self.stageFlightWaitLimit = stageFlightWaitLimit
    }

    public static func defaultStore(
        fileManager: FileManager = .default
    ) -> StagedSendAttachmentStore {
        let base = fileManager.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory
        return StagedSendAttachmentStore(
            rootURL: base
                .appendingPathComponent("OneDay", isDirectory: true)
                .appendingPathComponent(
                    "PendingSendAttachments", isDirectory: true
                ),
            fileManager: fileManager
        )
    }

    private func entryDirectory(_ entryID: UUID) -> URL {
        rootURL.appendingPathComponent(
            entryID.uuidString, isDirectory: true
        )
    }

    private func manifestURL(_ entryID: UUID) -> URL {
        entryDirectory(entryID).appendingPathComponent("manifest.json")
    }

    /// 原子换入：先在同级临时目录写全文件与 manifest，
    /// 再替换正式目录。进程在写入中途退出时，旧的完
    /// 整暂存仍在；没有旧暂存时只会留下无 manifest
    /// 的临时目录，load 读作空，不会半条重建。
    @discardableResult
    public func stage(
        entryID: UUID, payloads: [StagedSendPayload]
    ) throws -> [StagedSendAttachment] {
        try fileManager.createDirectory(
            at: rootURL, withIntermediateDirectories: true
        )
        let finalDirectory = entryDirectory(entryID)
        let temporaryDirectory = rootURL.appendingPathComponent(
            ".\(entryID.uuidString).tmp-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: temporaryDirectory, withIntermediateDirectories: true
        )
        defer {
            try? fileManager.removeItem(at: temporaryDirectory)
        }

        var records: [StagedSendAttachment] = []
        for (index, payload) in payloads.enumerated() {
            let safeName = (payload.name as NSString).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = safeName.isEmpty ? "attachment" : safeName
            let relativePath = String(
                format: "%04d-%@", index, fileName
            )
            let url = temporaryDirectory.appendingPathComponent(
                relativePath
            )
            try payload.data.write(to: url, options: [.atomic])
            records.append(
                StagedSendAttachment(
                    fileName: fileName,
                    relativePath: relativePath,
                    byteCount: payload.data.count,
                    sha256: Data(SHA256.hash(data: payload.data))
                )
            )
        }
        let manifest = try JSONEncoder().encode(records)
        try manifest.write(
            to: temporaryDirectory.appendingPathComponent("manifest.json"),
            options: [.atomic]
        )

        if fileManager.fileExists(atPath: finalDirectory.path) {
            try fileManager.removeItem(at: finalDirectory)
        }
        try fileManager.moveItem(
            at: temporaryDirectory, to: finalDirectory
        )
        return records
    }

    /// §410：stage 的离主线程版——写盘整段走独立任务，
    /// 调用方（发送链主 actor）只等结果不付字节成本；
    /// 语义与 stage 逐项一致（原子换入、manifest 最后写）
    @discardableResult
    public func stageAsync(
        entryID: UUID, payloads: [StagedSendPayload]
    ) async throws -> [StagedSendAttachment] {
        beginStageFlight(entryID)
        return try await Task.detached(priority: .userInitiated) {
            // §410 接管修：在飞销账落写任务内——挂外层
            // defer 时调用方取消会先于写完销账、读侧提
            // 前放行；与 stageDetached 同式，写落定才销
            defer { self.endStageFlight(entryID) }
            return try self.stage(
                entryID: entryID, payloads: payloads
            )
        }.value
    }

    /// §410：即发即走版（发送链落点用）：写失败不拦发送
    /// （与旧 `try? stage` 同口径）；完成由在飞登记兜底，
    /// 读侧 loadPayloads/transfer/remove 会等它落定再动
    public func stageDetached(
        entryID: UUID, payloads: [StagedSendPayload], replacing: Bool = false
    ) {
        // 同一条消息的编辑必须在旧写入之后执行。不同消息仍可并行。
        stageFlightCondition.lock()
        defer { stageFlightCondition.unlock() }
        let queue = pendingWrites[entryID] ?? DispatchQueue(
            label: "OneDay.stagedSend.\(entryID)", qos: .userInitiated)
        pendingWrites[entryID] = queue
        stageFlightCounts[entryID, default: 0] += 1
        queue.async {
            defer { self.endStageFlight(entryID) }
            if replacing {
                try? self.fileManager.removeItem(at: self.entryDirectory(entryID))
                if payloads.isEmpty { return }
            }
            _ = try? self.stage(entryID: entryID, payloads: payloads)
        }
    }

    /// 该条目是否有 stage 正在后台写（§410 钉测/诊断用）
    public func stageInFlight(entryID: UUID) -> Bool {
        stageFlightCondition.lock()
        defer { stageFlightCondition.unlock() }
        return (stageFlightCounts[entryID] ?? 0) > 0
    }

    /// 在飞登记的进/出（internal：钉测要能模拟
    /// 「写者永不落定」的卡死形态，生产调用点仍
    /// 只在 stageAsync/stageDetached 内）
    func beginStageFlight(_ entryID: UUID) {
        stageFlightCondition.lock()
        stageFlightCounts[entryID, default: 0] += 1
        stageFlightCondition.unlock()
    }

    func endStageFlight(_ entryID: UUID) {
        stageFlightCondition.lock()
        let remaining = (stageFlightCounts[entryID] ?? 1) - 1
        if remaining > 0 {
            stageFlightCounts[entryID] = remaining
        } else {
            stageFlightCounts.removeValue(forKey: entryID)
            pendingWrites[entryID] = nil
        }
        stageFlightCondition.broadcast()
        stageFlightCondition.unlock()
    }

    /// 读/移/删条目目录前等在飞 stage 落定（无人在飞时
    /// 立即返回）；只等同条目，不挡其他条目的读写。
    ///
    /// 2026-12-02 卡死批改带截止等待：旧口径
    /// `NSCondition.wait()` 无超时——写者在后台任务
    /// 里跑，若进程在写盘途中被系统挂起（退后台冻
    /// 结）、或写者迟迟不落定，等待方跟着无限期停
    /// 驻。本等待可达主线程（重发取数 loadPaylo-
    /// ads、点取消 remove、未发送编辑的暂存清理都
    /// 是 UI 动作直调），主线程一旦停在 pthread 条
    /// 件等待上，应用 CPU 归零、既完不成手头动作、
    /// 也跑不了退出收尾——与 process-exit 看门狗
    /// 「Failed to terminate gracefully after
    /// 5.0s」四条崩溃记录的栈形逐项吻合（故障线程
    /// 顶 libsystem_kernel→libsystem_pthread、应
    /// 用 CPU 0%）。改法按「必须等的设短超时、超
    /// 时放行」：等满 stageFlightWaitLimit 仍未落
    /// 定即返回 false，各调用点按自家语义收尾
    /// （读/移抛 stageStillInFlight、删跳过本趟由
    /// prune 补账）；在飞写盘不被打断，落定后结
    /// 果照常可读，不丢任何已定版落盘语义。
    @discardableResult
    func waitForStageFlight(_ entryID: UUID) -> Bool {
        stageFlightCondition.lock()
        let deadline = Date().addingTimeInterval(
            stageFlightWaitLimit
        )
        while (stageFlightCounts[entryID] ?? 0) > 0 {
            if !stageFlightCondition.wait(until: deadline) {
                break
            }
        }
        let settled = (stageFlightCounts[entryID] ?? 0) == 0
        stageFlightCondition.unlock()
        return settled
    }

    public func manifest(
        entryID: UUID
    ) throws -> [StagedSendAttachment] {
        let url = manifestURL(entryID)
        guard fileManager.fileExists(atPath: url.path) else {
            return []
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(
            [StagedSendAttachment].self, from: data
        )
    }

    /// 按 manifest 顺序重建载荷，并逐个核对字节数；
    /// 文件缺失/损坏时抛错，不许静默退化成纯文本。
    public func loadPayloads(
        entryID: UUID
    ) throws -> [StagedSendPayload] {
        // 超时放行（2026-12-02 卡死批）：抛
        // stageStillInFlight、本次按无暂存收尾
        // （调用方 try? 口径不变）；绝不许拿半写
        // 目录读出残缺载荷，也绝不许无限期等下去
        guard waitForStageFlight(entryID) else {
            throw StagedSendAttachmentStoreError
                .stageStillInFlight
        }
        let records = try manifest(entryID: entryID)
        let directory = entryDirectory(entryID)
        return try records.map { record in
            let url = directory.appendingPathComponent(
                record.relativePath
            )
            guard fileManager.fileExists(atPath: url.path) else {
                throw StagedSendAttachmentStoreError.missingFile(
                    record.fileName
                )
            }
            let data = try Data(contentsOf: url)
            guard data.count == record.byteCount else {
                throw StagedSendAttachmentStoreError.byteCountMismatch(
                    record.fileName
                )
            }
            if let expected = record.sha256, Data(SHA256.hash(data: data)) != expected {
                throw StagedSendAttachmentStoreError.digestMismatch(record.fileName)
            }
            return StagedSendPayload(name: record.fileName, data: data)
        }
    }

    /// 失败条目复制到线程末尾重发时，暂存随新条目
    /// id 转移；旧 id 不再保留同一批文件。
    public func transfer(
        from sourceID: UUID, to destinationID: UUID
    ) throws {
        guard sourceID != destinationID else { return }
        // 超时放行（2026-12-02 卡死批）：不许在写
        // 者半途搬目录（会把原子换入撕成两半），
        // 抛 stageStillInFlight 让调用方下次再移
        guard waitForStageFlight(sourceID) else {
            throw StagedSendAttachmentStoreError
                .stageStillInFlight
        }
        let source = entryDirectory(sourceID)
        guard fileManager.fileExists(atPath: source.path) else {
            return
        }
        let destination = entryDirectory(destinationID)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.createDirectory(
            at: rootURL, withIntermediateDirectories: true
        )
        try fileManager.moveItem(at: source, to: destination)
    }

    public func remove(entryID: UUID) throws {
        // 超时放行（2026-12-02 卡死批）：删除是清
        // 理动作，写者未落定时本趟跳过，不在此与
        // 写者抢目录、更不许无限期等下去。内核0期
        // 起无名单清扫补账：宁可留暂存，不误删附件
        guard waitForStageFlight(entryID) else { return }
        let directory = entryDirectory(entryID)
        if fileManager.fileExists(atPath: directory.path) {
            try fileManager.removeItem(at: directory)
        }
    }

    /// 暂存清扫（合流修复）：只删条目已不存在的暂
    /// 存目录。keeping 必须是本地库全量条目集（调用
    /// 方 fail-closed：全量取不到整趟不清）——拿最近
    /// 名单清共享目录是 0 期保数据闸明令删除的形态，
    /// 本函数不接受名单口径。在飞写盘条目跳过。
    public func prune(keeping validEntryIDs: Set<UUID>, modifiedBefore cutoff: Date? = nil) throws {
        guard fileManager.fileExists(atPath: rootURL.path)
        else { return }
        for name in try fileManager.contentsOfDirectory(
            atPath: rootURL.path) {
            if name.hasPrefix("."), name.contains(".tmp-") {
                let parts = String(name.dropFirst()).components(separatedBy: ".tmp-")
                if parts.count == 2, let id = UUID(uuidString: parts[0]), UUID(uuidString: parts[1]) != nil,
                   !stageInFlight(entryID: id) {
                    let url = rootURL.appendingPathComponent(name)
                    if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                       modified.timeIntervalSinceNow < -86400 {
                        try? fileManager.removeItem(at: url)
                    }
                }
                continue
            }
            guard let id = UUID(uuidString: name),
                  !validEntryIDs.contains(id)
            else { continue }
            guard !stageInFlight(entryID: id) else { continue }
            if let cutoff {
                guard let date = try? entryDirectory(id).resourceValues(
                    forKeys: [.contentModificationDateKey]).contentModificationDate, date < cutoff
                else { continue }
            }
            try remove(entryID: id)
        }
    }

}

/// 服务端会话历史分页计划。`/messages` 分页口径
/// §331 订正：服务端（网关 8642 与面板 9119 两面）
/// 的 order 只认 oldest/latest——旧注释「OpenAPI
/// 冻结、按 desc 取页」是错误假设，desc 会被新版
/// 服务端以 400 invalid_pagination 拒（2026-11-18
/// 重装三连之三）。客户端按 latest 取最新页（页内
/// 时序），再把每页按消息 id 升序落盘，offset 只
/// 前进、不整表回拉。
public enum SessionHistoryPagePlanner {
    public static let pageSize = 100

    public static func nextOffset(
        currentOffset: Int, receivedCount: Int, pageSize: Int = pageSize
    ) -> Int? {
        guard receivedCount >= pageSize, pageSize > 0 else {
            return nil
        }
        return currentOffset + receivedCount
    }

    public static func chronological(
        _ messages: [SessionMessage]
    ) -> [SessionMessage] {
        messages.sorted { $0.id < $1.id }
    }

    public static func unseen(
        _ messages: [SessionMessage], seenIDs: Set<Double>
    ) -> [SessionMessage] {
        messages.filter { !seenIDs.contains($0.id) }
    }
}

/// 历史分页走查状态机（2026-12-12 性能批 5b）。
/// `/messages` 没有可用的向后游标：实查口径只有
/// limit/offset/order（oldest/latest），after_row_id
/// 是尾对账的水位参数、待服务端接入且方向向前，
/// timeline 的 next_cursor 只带 prompt 元数据、不
/// 带消息正文——回补只能 offset 向后翻。offset 翻
/// 页的终止判定收口在此，不许调用方各写一份：
/// - 短页（<pageSize）＝拉尽；
/// - 整页 id 全已见＝重复页（服务端忽略 offset／
///   窗口卡死）：立即终止，旧口径会无限翻下去、
///   每页整表重扫＋保存。窗口漂移（拉取期间会话
///   变长）的部分重叠不算重复页——只要有新 id 就
///   继续，offset 照常前进；
/// - 已知总数时设硬顶：唯一 id 数超过总数＋两页
///   余量仍不停（服务端每页造新 id 的病态形态）
///   同样终止。总数未知（0）不设顶，靠短页/重复
///   页终止。
/// uniqueCount 是处理量判据（与服务端总数对齐
/// 用）：重复/重叠 id 不重复计数，旧口径按页长累
/// 加会把重复页算成进度、误判拉齐。
public struct HistoryPageWalk: Sendable {
    public enum Decision: Equatable, Sendable {
        /// 继续翻下一页（nextOffset）
        case advance(nextOffset: Int)
        /// 短页拉尽，正常收官
        case exhausted
        /// 重复页/超顶：终止走查，拉齐与否由调用
        /// 方按 uniqueCount 对总数判定（未对齐＝
        /// partial，不许冒充 complete）
        case stuck
        /// 处理预算耗尽（内核4期）：单轮页数到顶
        /// 终止本轮，调用方标 partial/未同步续拉，
        /// 不许冒充拉齐、不许无限走查占主线程
        case budgetExhausted
    }

    public let pageSize: Int
    public let expectedTotal: Int
    /// 单轮处理预算（页）：默认 200 页×100 条，
    /// 长历史弱网一轮有界、余量下轮续拉
    public let maxPages: Int
    public private(set) var seenIDs: Set<Double> = []
    public private(set) var pagesAccepted = 0

    public init(
        pageSize: Int = SessionHistoryPagePlanner.pageSize,
        expectedTotal: Int = 0,
        maxPages: Int = 200
    ) {
        self.pageSize = pageSize
        self.expectedTotal = expectedTotal
        self.maxPages = max(1, maxPages)
    }

    public var uniqueCount: Int { seenIDs.count }

    /// 喂入一页的 id 集，返回下一步。currentOffset
    /// 是本页的请求偏移（advance 时按页长前进，与
    /// 既有 nextOffset 同口径）
    public mutating func accept(
        pageIDs: [Double], currentOffset: Int
    ) -> Decision {
        pagesAccepted += 1
        let fresh = pageIDs.filter { !seenIDs.contains($0) }
        seenIDs.formUnion(pageIDs)
        // 非空整页零新 id＝重复页（短页形态同论）；
        // 空页是拉尽、不是卡死
        if !pageIDs.isEmpty, fresh.isEmpty {
            return .stuck
        }
        if pageIDs.count < pageSize {
            return .exhausted
        }
        if expectedTotal > 0,
           uniqueCount > expectedTotal + 2 * pageSize {
            return .stuck
        }
        if pagesAccepted >= maxPages {
            return .budgetExhausted
        }
        return .advance(
            nextOffset: currentOffset + pageIDs.count
        )
    }
}

/// 多文件上传的真实进度聚合：已完成文件字节数 +
/// 当前文件由 URLSession 回报的已发送比例。聚合值
/// 只前进不后退，避免多文件切换时百分比跳水。
public struct UploadProgressAggregator: Equatable, Sendable {
    public let totalBytes: Int
    private var completedBytes: Int = 0
    private var currentFileBytes: Int = 0
    private var currentFileFraction: Double = 0
    private var peak: Double = 0

    public init(fileSizes: [Int]) {
        totalBytes = fileSizes.reduce(0) { $0 + max(0, $1) }
    }

    public mutating func beginFile(size: Int) {
        currentFileBytes = max(0, size)
        currentFileFraction = 0
    }

    @discardableResult
    public mutating func updateCurrentFile(fraction: Double) -> Double {
        currentFileFraction = min(1, max(0, fraction))
        peak = max(peak, rawFraction)
        return peak
    }

    @discardableResult
    public mutating func finishCurrentFile() -> Double {
        completedBytes += currentFileBytes
        currentFileBytes = 0
        currentFileFraction = 0
        peak = max(peak, rawFraction)
        return peak
    }

    private var rawFraction: Double {
        guard totalBytes > 0 else { return 0 }
        let raw = (
            Double(completedBytes)
                + Double(currentFileBytes) * currentFileFraction
        ) / Double(totalBytes)
        return min(1, max(0, raw))
    }

    public var fractionCompleted: Double {
        max(peak, rawFraction)
    }
}

/// §237 P7：进度聚合的线程安全外壳——URLSession
/// 的进度回调在会话队列触发，与主线程的开始/收尾
/// 记账并发，聚合值本体是值类型，靠锁串行化读写；
/// 回调方拿到的是某一刻的聚合比例，只报数不决策。
public final class UploadProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var aggregator: UploadProgressAggregator

    public init(fileSizes: [Int]) {
        aggregator = UploadProgressAggregator(fileSizes: fileSizes)
    }

    public func beginFile(size: Int) {
        lock.lock()
        defer { lock.unlock() }
        aggregator.beginFile(size: size)
    }

    @discardableResult
    public func updateCurrentFile(fraction: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return aggregator.updateCurrentFile(fraction: fraction)
    }

    @discardableResult
    public func finishCurrentFile() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return aggregator.finishCurrentFile()
    }

    public var fractionCompleted: Double {
        lock.lock()
        defer { lock.unlock() }
        return aggregator.fractionCompleted
    }
}
