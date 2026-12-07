import CryptoKit
import Foundation
import OneDayCore

/// 文件后台下载器（文件发送三段接线·客户端，2026-12-06）。
///
/// 照 Telegram/WhatsApp 文档卡的下载语义：`URLSession`
/// 后台下载任务（`URLSessionDownloadTask`），系统级断点
/// 续传——杀 App 重进可续传；字节直接落盘、不进内存
/// （43MB／500MB 文件不撑内存）；进度按 file_id 记状
/// 态，与有序部件的 file 部件同键对位。
///
/// 与既有 `ChatFileStore` 的分工：ChatFileStore 走服务
/// 端工作区路径（`/api/files/download?path=…`，前台
/// `data(for:)` 整文件进内存、无续传）；本器只接文件
/// 部件的票据 URL（`/api/files/stream?ticket=…`），
/// 两器落盘目录也分开（`FileDownloads/` vs
/// `ChatFileCache/`），不混口径、不抢状态。
@MainActor
@Observable
final class FileDownloadStore: NSObject {
    static let shared = FileDownloadStore()

    /// 后台会话标识（系统按它在杀进程后找回任务）
    static let backgroundIdentifier = "site.didichou.oneday.filedownload"

    enum Phase: Equatable {
        case idle
        case downloading(received: Int64, expected: Int64)
        case downloaded(URL)
        case failed
    }

    private(set) var states: [String: Phase] = [:]

    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var ticketRequests: [String: Task<Void, Never>] = [:]
    private var ticketRenewals: [String: () async throws -> FilePart] = [:]
    private var metas: [String: FilePart] = [:]
    private var progressSeen: [String: Int64] = [:]
    private var pausedIDs: Set<String> = []
    private var backgroundCompletion: (() -> Void)?
    private var owner = ServerStorageScope.shared.activeHash

    func activateCurrentAccount() {
        let next = ServerStorageScope.shared.activeHash
        guard next != owner else { return }
        for task in ticketRequests.values { task.cancel() }
        for task in tasks.values { task.cancel() }
        ticketRequests = [:]
        tasks = [:]
        ticketRenewals = [:]
        pausedIDs = []
        states = [:]
        metas = [:]
        progressSeen = [:]
        owner = next
        restoreFromDisk()
        reattachInflightTasks()
    }

    nonisolated private static func identity(_ task: URLSessionTask) -> (owner: String, id: String)? {
        guard let description = task.taskDescription, let split = description.firstIndex(of: "/") else { return nil }
        return (String(description[..<split]), String(description[description.index(after: split)...]))
    }

    func seedUploadedFile(_ file: FilePart, data: Data) async {
        if let ready = localURL(for: file) {
            states[file.fileID] = .downloaded(ready)
            return
        }
        let cachedOwner = owner
        let url = Self.finalURL(for: file)
        do {
            try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            }.value
            guard cachedOwner == owner, !Task.isCancelled else { return }
            metas[file.fileID] = file
            saveMeta(file)
            states[file.fileID] = .downloaded(url)
        } catch {
            // The server receipt is durable. An eviction or full cache can be retried by ticket.
        }
    }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(
            withIdentifier: Self.backgroundIdentifier
        )
        config.isDiscretionary = false
        config.waitsForConnectivity = true
        config.sessionSendsLaunchEvents = true
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "site.didichou.oneday.filedownload"
        session = URLSession(
            configuration: config, delegate: self, delegateQueue: queue
        )
        restoreFromDisk()
        reattachInflightTasks()
    }

    // MARK: - 状态读

    func state(for fileID: String) -> Phase {
        if let recorded = states[fileID] { return recorded }
        return .idle
    }

    /// 已落盘的本地文件（大小已知时须吻合，防半截
    /// 文件冒充已下载，与 ChatFileStore 同口径）
    func localURL(for file: FilePart) -> URL? {
        let url = Self.finalURL(for: metas[file.fileID] ?? file)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        if let expected = file.fileSize,
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           let actual = attrs[.size] as? Int64,
           actual != expected {
            return nil
        }
        return url
    }

    // MARK: - 开始／暂停／重试

    func start(_ file: FilePart, appState: AppState) {
        guard file.isCatalogFile else {
            if let config = appState.config, let resolved = file.resolvingDownloadURL(using: config) {
                start(resolved)
            } else {
                states[file.fileID] = .failed
            }
            return
        }
        let id = file.fileID
        if let ready = localURL(for: file) {
            states[id] = .downloaded(ready)
            return
        }
        guard tasks[id] == nil, ticketRequests[id] == nil else { return }
        ticketRenewals[id] = { [weak appState] in
            guard let appState else { throw CancellationError() }
            return try await appState.performGateway { client, config, key in
                let ticket = try await client.fileCatalogTicket(config: config, apiKey: key, fileID: id)
                guard ticket.fileID == id, let url = ticket.resolvedDownloadURL(using: config) else {
                    throw FileDownloadError.invalidTicket
                }
                let resolved = FilePart(
                    fileID: id, fileName: file.fileName, fileSize: file.fileSize ?? ticket.fileSize,
                    mimeType: file.mimeType ?? ticket.mimeType, sha256: ticket.sha256,
                    downloadURL: url, isCatalogFile: true
                )
                guard resolved.isFirstPartyTicketURL else { throw FileDownloadError.invalidTicket }
                return resolved
            }
        }
        if case .failed = state(for: id) {
            renewTicket(for: file)
        } else if let existing = metas[id], existing.isFirstPartyTicketURL {
            start(existing)
        } else {
            renewTicket(for: file)
        }
    }

    private func renewTicket(for file: FilePart) {
        let id = file.fileID
        guard let renew = ticketRenewals.removeValue(forKey: id) else {
            states[id] = .failed
            return
        }
        states[id] = .downloading(received: 0, expected: file.fileSize ?? -1)
        let requestOwner = owner
        ticketRequests[id] = Task {
            do {
                let renewed = try await renew()
                try Task.checkCancellation()
                ticketRequests[id] = nil
                start(renewed)
            } catch {
                guard !Task.isCancelled else { return }
                ticketRequests[id] = nil
                states[id] = .failed
            }
        }
    }

    /// 开始或续传：同 file_id 单飞；已落盘直接回
    /// downloaded；有续传数据走 `withResumeData`，
    /// 否则新起任务。票据 URL 本身即凭证，一般不
    /// 需 Bearer；服务端另有要求时调用方传 token。
    func start(_ file: FilePart, bearerToken: String? = nil) {
        if let ready = localURL(for: file) {
            states[file.fileID] = .downloaded(ready)
            return
        }
        if tasks[file.fileID] != nil { return }
        // 下载地址换过（票据重发）：旧续传数据失效，
        // 丢弃后全新下载，不拿旧断点赌新地址
        if let old = metas[file.fileID],
           old.downloadURL != file.downloadURL {
            try? FileManager.default.removeItem(at: Self.resumeURL(for: file))
        }
        metas[file.fileID] = file
        saveMeta(file)
        pausedIDs.remove(file.fileID)
        states[file.fileID] = .downloading(received: 0, expected: file.fileSize ?? -1)
        progressSeen[file.fileID] = 0
        let task: URLSessionDownloadTask
        if let resumeData = try? Data(contentsOf: Self.resumeURL(for: file)),
           !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            guard let url = file.downloadURL,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  url.host != nil
            else {
                // 无地址，或地址仍是相对形态（未经呈
                // 现层按服务器配置解析）：明确置失败
                // 态，不把相对地址喂 URLSession（必
                // -1002 且无从续传），不静默吞。
                states[file.fileID] = .failed
                return
            }
            var request = URLRequest(url: url)
            if let bearerToken, !bearerToken.isEmpty {
                request.setValue(
                    "Bearer \(bearerToken)",
                    forHTTPHeaderField: "Authorization"
                )
            }
            task = session.downloadTask(with: request)
        }
        task.taskDescription = owner + "/" + file.fileID
        tasks[file.fileID] = task
        task.resume()
    }

    /// 暂停：取消并产出续传数据落盘（下次 start 续
    /// 传）；状态回 idle，不挂失败
    func pause(_ fileID: String) {
        if let request = ticketRequests.removeValue(forKey: fileID) {
            request.cancel()
            states[fileID] = .idle
            return
        }
        guard let task = tasks[fileID], !pausedIDs.contains(fileID),
              task.state == .running else { return }
        pausedIDs.insert(fileID)
        task.cancel(byProducingResumeData: { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self, self.tasks[fileID] === task else { return }
                if let data, let file = self.metas[fileID] {
                    try? data.write(to: Self.resumeURL(for: file), options: .atomic)
                }
                guard self.tasks[fileID] === task else { return }
                self.tasks[fileID] = nil
                self.pausedIDs.remove(fileID)
                self.states[fileID] = .idle
            }
        })
    }

    // MARK: - 后台唤醒

    /// AppDelegate 接系统后台唤醒回调后调入：全部
    /// 后台事件处理完时由 `urlSessionDidFinishEvents`
    /// 调 handler 放行系统挂起
    func handleBackgroundEvents(completionHandler: @escaping () -> Void) {
        backgroundCompletion = completionHandler
    }

    // MARK: - 落盘布局

    static func baseDirectory() -> URL {
        ServerStorageScope.shared.cachesDirectory(subdirectory: "FileDownloads")
    }

    static func directory(for file: FilePart) -> URL {
        baseDirectory()
            .appendingPathComponent(ChatFileStore.hashKey(for: file.fileID), isDirectory: true)
    }

    static func finalURL(for file: FilePart) -> URL {
        directory(for: file).appendingPathComponent("content", isDirectory: true)
            .appendingPathComponent(sanitizedName(file.fileName))
    }

    static func resumeURL(for file: FilePart) -> URL {
        directory(for: file).appendingPathComponent("resume.data")
    }

    static func metaURL(for file: FilePart) -> URL {
        directory(for: file).appendingPathComponent("meta.json")
    }

    static func sanitizedName(_ name: String) -> String {
        let base = (name as NSString).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ["", ".", ".."].contains(cleaned) ? "file" : cleaned
    }

    private func saveMeta(_ file: FilePart) {
        let url = Self.metaURL(for: file)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(file)
            try data.write(to: url, options: .atomic)
        } catch {
            // 元数据落盘失败不阻断下载主流程；进程重
            // 启后该文件回 idle、用户点按重新开始
        }
    }

    /// 重启恢复（磁盘态）：元数据在册且成品在盘
    /// （大小吻合）→ downloaded；其余回 idle（续传
    /// 数据在盘时下次 start 自动续上）
    private func restoreFromDisk() {
        let fm = FileManager.default
        let base = Self.baseDirectory()
        guard let dirs = try? fm.contentsOfDirectory(
            at: base, includingPropertiesForKeys: nil
        ) else { return }
        for dir in dirs {
            let metaURL = dir.appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: metaURL),
                  let file = try? JSONDecoder().decode(FilePart.self, from: data)
            else { continue }
            metas[file.fileID] = file
            if let ready = localURL(for: file) {
                states[file.fileID] = .downloaded(ready)
            } else {
                states[file.fileID] = .idle
            }
        }
    }

    /// 重启恢复（在途任务）：后台会话在系统侧活着，
    /// 杀进程后任务仍在跑——按 taskDescription 认领
    /// 回来，进度继续走代理回调
    private func reattachInflightTasks() {
        session.getAllTasks { [weak self] allTasks in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for task in allTasks {
                    guard let download = task as? URLSessionDownloadTask,
                          let identity = Self.identity(download), identity.owner == self.owner,
                          self.metas[identity.id] != nil, download.state != .canceling, download.state != .completed
                    else { continue }
                    let fileID = identity.id
                    self.tasks[fileID] = download
                    let received = download.countOfBytesReceived
                    let expected = download.countOfBytesExpectedToReceive
                    self.states[fileID] = .downloading(
                        received: received, expected: expected
                    )
                }
            }
        }
    }

    private func noteProgress(
        fileID: String, received: Int64, expected: Int64
    ) {
        // 节流：每 ≥64KB 或到满才刷新一次状态，防高频
        // 回调把卡面拖进重绘风暴（与 ChatFileStore 同口径）
        let last = progressSeen[fileID] ?? 0
        guard received - last >= 65_536
                || (expected > 0 && received >= expected)
        else { return }
        progressSeen[fileID] = received
        if tasks[fileID] != nil {
            states[fileID] = .downloading(received: received, expected: expected)
        }
    }
}

// MARK: - URLSessionDownloadDelegate（系统回调在代理队列，
// 状态写回主线程；任务失败的续传数据是唯一跨进程断点）
extension FileDownloadStore: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let identity = Self.identity(downloadTask) else { return }
        let fileID = identity.id
        Task { @MainActor [weak self] in
            guard let self, self.tasks[fileID] === downloadTask else { return }
            self.noteProgress(
                fileID: fileID, received: totalBytesWritten,
                expected: totalBytesExpectedToWrite
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let identity = Self.identity(downloadTask) else { return }
        let fileID = identity.id
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode
        if status == 401 || status == 403 {
            Task { @MainActor [weak self] in
                guard let self, self.tasks[fileID] === downloadTask,
                      let file = self.metas[fileID] else { return }
                self.tasks[fileID] = nil
                self.renewTicket(for: file)
            }
            return
        }
        // URLSession removes its temporary file as soon as this delegate returns.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            guard let status, (200...299).contains(status) else {
                throw FileDownloadError.invalidTicket
            }
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            Task { @MainActor [weak self] in
                guard let self, self.tasks[fileID] === downloadTask else { return }
                self.tasks[fileID] = nil
                self.ticketRenewals[fileID] = nil
                self.states[fileID] = .failed
            }
            return
        }
        Task { @MainActor [weak self] in
            let fm = FileManager.default
            defer { try? fm.removeItem(at: staged) }
            guard let self, self.tasks[fileID] === downloadTask,
                  let file = self.metas[fileID] else { return }
            defer {
                if self.tasks[fileID] === downloadTask {
                    self.tasks[fileID] = nil
                    self.ticketRenewals[fileID] = nil
                }
            }
            do {
                try await Task.detached(priority: .utility) {
                    if let expected = file.fileSize {
                        let actual = try FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int64
                        guard actual == expected else { throw FileDownloadError.sizeMismatch }
                    }
                    if let sha = file.sha256, try Self.sha256Hex(of: staged).lowercased() != sha.lowercased() {
                        throw FileDownloadError.checksumMismatch
                    }
                }.value
                guard self.owner == identity.owner, self.tasks[fileID] === downloadTask else { return }
                let dest = Self.finalURL(for: file)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: staged)
                } else {
                    try fm.moveItem(at: staged, to: dest)
                }
                try? fm.removeItem(at: Self.resumeURL(for: file))
                self.states[fileID] = .downloaded(dest)
            } catch {
                guard self.owner == identity.owner, self.tasks[fileID] === downloadTask else { return }
                self.states[fileID] = .failed
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let identity = Self.identity(task) else { return }
        let fileID = identity.id
        Task { @MainActor [weak self] in
            guard let self, self.tasks[fileID] === task else { return }
            // 成功收尾走 didFinishDownloadingTo，此处
            // 只处理失败／取消；用户暂停不挂失败
            if self.pausedIDs.contains(fileID) {
                return
            }
            guard let error else { return }
            if (error as NSError).code == NSURLErrorCancelled {
                self.tasks[fileID] = nil
                self.states[fileID] = .idle
                return
            }
            // 失败留续传数据：下次 start 自动续上
            if let resumeData = (error as NSError)
                .userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
               let file = self.metas[fileID] {
                try? resumeData.write(
                    to: Self.resumeURL(for: file), options: .atomic
                )
            }
            self.tasks[fileID] = nil
            self.states[fileID] = .failed
        }
    }

    nonisolated func urlSessionDidFinishEvents(
        forBackgroundURLSession session: URLSession
    ) {
        Task { @MainActor [weak self] in
            guard let self, let handler = self.backgroundCompletion else { return }
            self.backgroundCompletion = nil
            handler()
        }
    }

    /// 流式 SHA-256（1MB 分块读，不整文件进内存）
    nonisolated private static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum FileDownloadError: Error {
    case sizeMismatch
    case checksumMismatch
    case invalidTicket
}
