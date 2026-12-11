import CryptoKit
import Foundation
import OneDayCore
import os

// MARK: - HermesClient 反应、工作区文件与 Kanban 域（#37 模块化拆分）

extension HermesClient {
    // MARK: - 跨会话待批与消息反应（纯原生 Hermes 适配，零 /v1/approvals、零 /v1/reactions 404）

    func listApprovals(
        config: ServerConfig, apiKey: String
    ) async throws -> ApprovalsListResponse {
        try await getJSON(config: config, path: "/v1/approvals", endpoint: "审批记录", bearer: apiKey)
    }

    func resolveApproval(
        config: ServerConfig, apiKey: String,
        requestID: String, choice: String, reason: String?
    ) async throws {
        var body: [String: JSONValue] = ["choice": .string(choice)]
        if let reason { body["reason"] = .string(reason) }
        let id = requestID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? requestID
        try await sendJSON(config: config, path: "/v1/approvals/\(id)", method: "POST",
                           endpoint: "提交审批", body: body, bearer: apiKey)
    }

    func routeProbe(
        config: ServerConfig, apiKey: String?, path: String
    ) async -> RouteProbeResult? {
        var request = URLRequest(url: config.endpoint(path))
        request.timeoutInterval = 15
        if let apiKey {
            request.setValue(
                "Bearer \(apiKey)", forHTTPHeaderField: "Authorization"
            )
        }
        guard let (data, http) = try? await dataRequest(request)
        else { return nil }
        return RouteProbeResult(
            status: http.statusCode,
            errorCode: Self.gatewayErrorCode(from: data)
        )
    }

    /// 纯原生消息反应：持久化至工作区 `oneday/reactions/<sessionID>.json`（原生 `/api/files` 读写，多端同步）
    func setReaction(
        config: ServerConfig, apiKey: String,
        sessionID: String, rowID: Int, emoji: String
    ) async throws -> ReactionUpdate {
        try await updateNativeReaction(
            config: config, sessionID: sessionID, rowID: rowID, emoji: emoji
        )
    }

    func clearReaction(
        config: ServerConfig, apiKey: String,
        sessionID: String, rowID: Int
    ) async throws -> ReactionUpdate {
        try await updateNativeReaction(
            config: config, sessionID: sessionID, rowID: rowID, emoji: nil
        )
    }

    private func updateNativeReaction(
        config: ServerConfig, sessionID: String, rowID: Int, emoji: String?
    ) async throws -> ReactionUpdate {
        let safeSession = sessionID.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : Character("_") }
        let root = (try? await HermesWorkspaceRoot.resolve(using: self, config: config)) ?? ""
        let relPath = "oneday/reactions/\(String(safeSession)).json"
        let fullPath = root.isEmpty ? relPath : "\(root)/\(relPath)"

        var table: [String: [MessageReaction]] = [:]
        if let existing = try? await fileData(config: config, path: fullPath),
           let decoded = try? JSONDecoder().decode([String: [MessageReaction]].self, from: existing) {
            table = decoded
        }

        let key = String(rowID)
        let current = table[key] ?? []
        let updated = MessageReactions.applying(
            own: emoji, to: current, at: Date().timeIntervalSince1970
        )
        if updated.isEmpty {
            table.removeValue(forKey: key)
        } else {
            table[key] = updated
        }

        if let data = try? JSONEncoder().encode(table) {
            let dataURL = "data:application/json;base64,\(data.base64EncodedString())"
            try? await uploadFile(
                config: config, path: fullPath, dataURL: dataURL, overwrite: true
            )
        }
        return ReactionUpdate(rowID: Double(rowID), reactions: updated)
    }

    // MARK: - 工作区文件与系统（0.2.1）

    func files(config: ServerConfig, path: String?) async throws -> FilesListing {
        var query: [URLQueryItem] = []
        if let path, !path.isEmpty {
            query.append(URLQueryItem(name: "path", value: path))
        }
        return try await getJSON(
            config: config, path: "/api/files", endpoint: L10n.string("文件列表"), query: query
        )
    }

    func serverNotifications(
        config: ServerConfig
    ) async throws -> ServerNotificationListResponse {
        try await getJSON(
            config: config, path: "/api/plugins/oneday/notifications",
            endpoint: L10n.string("通知账本"),
            query: [URLQueryItem(name: "limit", value: "50")]
        )
    }

    func inboxReceipts(config: ServerConfig, lookup: [String], read: [String], removed: [String]) async throws -> InboxReceipts {
        try await sendJSONDecoding(config: config, path: "/api/plugins/oneday/notifications/receipts", method: "POST", endpoint: "通知同步", body: [
            "lookup": .array(lookup.map(JSONValue.string)), "read": .array(read.map(JSONValue.string)),
            "removed": .array(removed.map(JSONValue.string))
        ])
    }

    func markServerNotificationsRead(
        config: ServerConfig, ids: [Int]
    ) async throws {
        guard !ids.isEmpty else { return }
        try await sendJSON(
            config: config, path: "/api/plugins/oneday/notifications/read",
            method: "POST", endpoint: L10n.string("通知已读"),
            body: ["ids": .array(ids.map { .number(Double($0)) })]
        )
    }

    func deleteFile(config: ServerConfig, path: String, recursive: Bool) async throws {
        try await sendJSON(
            config: config, path: "/api/files", method: "DELETE",
            endpoint: L10n.string("删除文件"),
            body: ["path": .string(path), "recursive": .bool(recursive)]
        )
    }

    func fileData(config: ServerConfig, path: String) async throws -> Data {
        try await fileData(config: config, path: path, revalidate: false)
    }

    func fileData(config: ServerConfig, path: String, revalidate: Bool) async throws -> Data {
        var request = URLRequest(
            url: url(
                config: config, path: "/api/files/download",
                query: [URLQueryItem(name: "path", value: path)]
            )
        )
        if revalidate {
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        }
        let (data, http) = try await dataRequest(request)
        guard http.statusCode == 200 else {
            throw HermesError.unexpectedStatus(endpoint: L10n.string("文件下载"), status: http.statusCode)
        }
        return data
    }

    /// §452 实现：照 §237 P7 上传先例——每请求新建会
    /// 话挂本请求的 delegate 取字节回调，cookie 走
    /// .shared 同一存储、鉴权口径与 dataRequest 一
    /// 致，用完即 invalidate。Task 取消传导取消底层
    /// 任务，URLError.cancelled 归一 Cancellation-
    /// Error（调用方按用户取消收尾、不挂失败标记）
    func fileDataWithProgress(
        config: ServerConfig, path: String,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> Data {
        let request = URLRequest(
            url: url(
                config: config, path: "/api/files/download",
                query: [URLQueryItem(name: "path", value: path)]
            )
        )
        let delegate = DownloadProgressDelegate(onProgress: onProgress)
        let downloadSession = OneDayHTTPTransport.makeSession(
            timeout: 60,
            waitsForConnectivity: true,
            delegate: delegate
        )
        defer { downloadSession.finishTasksAndInvalidate() }
        let data: Data
        let http: HTTPURLResponse
        do {
            let (rawData, response) = try await downloadSession.data(
                for: request, delegate: delegate
            )
            guard let httpResponse = response as? HTTPURLResponse else {
                throw HermesError.unreachable(L10n.string("无响应"))
            }
            data = rawData
            http = httpResponse
        } catch let urlError as URLError
        where urlError.code == .cancelled {
            throw CancellationError()
        } catch let error as HermesError {
            throw error
        } catch {
            throw mapNetworkError(error)
        }
        guard http.statusCode == 200 else {
            throw HermesError.unexpectedStatus(endpoint: L10n.string("文件下载"), status: http.statusCode)
        }
        onTransportSuccess?()
        return data
    }

    func uploadFile(
        config: ServerConfig, path: String, dataURL: String, overwrite: Bool
    ) async throws {
        // data_url 是 base64 JSON 体（25MB 原始上限膨胀后约
        // 34MB），超时给 180 秒；服务端回执不解码，落定以
        // 调用方回读列表对账为准（sendJSON 既有口径）
        try await sendJSON(
            config: config, path: "/api/files/upload", method: "POST",
            endpoint: L10n.string("文件上传"),
            body: [
                "path": .string(path),
                "data_url": .string(dataURL),
                "overwrite": .bool(overwrite),
            ],
            timeout: 180
        )
    }

    func uploadAttachment(
        config: ServerConfig, path: String, dataURL: String
    ) async throws -> ManagedFileUploadReceipt {
        // 与 uploadFile 同端点同超时（data_url 体积约
        // 原始 1.37 倍），差异只在解码回执取 entry
        // .path；回执不合格（无绝对路径）在调用方判
        // 失败有声，不在此处吞
        var request = URLRequest(
            url: config.endpoint("/api/files/upload")
        )
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        // §410：JSON 体编码下主线程——旧链在调用方
        // actor 上下文同步成形整份体
        request.httpBody = try await Self.encodeUploadBodyDetached(
            path: path, dataURL: dataURL
        )
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.unexpectedStatus(
                endpoint: L10n.string("文件上传"), status: http.statusCode
            )
        }
        do {
            return try decoder.decode(
                ManagedFileUploadReceipt.self, from: data
            )
        } catch {
            throw HermesError.decodingFailed(endpoint: L10n.string("文件上传"))
        }
    }

    /// §237 P7 实现：同一请求改走带 delegate 的
    /// upload task——didSendBodyData 的已发送字节是
    /// 唯一进度源（此前 data(for:) 无字节回调、界面
    /// 只能假菊花）；每请求新建会话以挂本请求的
    /// delegate，cookie 仍走 .shared 同一存储，鉴权
    /// 口径与 dataRequest 一致；用完即 invalidate。
    /// Swift Task 取消会传导取消底层 upload task，
    /// URLError.cancelled 在此归一为 Cancellation-
    /// Error，调用方按「用户停止」语义收尾、不挂
    /// 失败标记。
    func uploadAttachment(
        config: ServerConfig, path: String, dataURL: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ManagedFileUploadReceipt {
        var request = URLRequest(
            url: config.endpoint("/api/files/upload")
        )
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        let body: Data
        do {
            // §410：同上，编码移独立任务
            body = try await Self.encodeUploadBodyDetached(
                path: path, dataURL: dataURL
            )
        } catch {
            throw HermesError.decodingFailed(
                endpoint: L10n.string("文件上传")
            )
        }
        let delegate = UploadProgressDelegate(onProgress: onProgress)
        let uploadSession = OneDayHTTPTransport.makeSession(
            timeout: 180,
            waitsForConnectivity: true,
            delegate: delegate
        )
        defer { uploadSession.finishTasksAndInvalidate() }
        let data: Data
        let http: HTTPURLResponse
        do {
            let (rawData, response) = try await uploadSession.upload(
                for: request, from: body
            )
            guard let httpResponse = response as? HTTPURLResponse
            else {
                throw HermesError.unreachable(L10n.string("无响应"))
            }
            data = rawData
            http = httpResponse
        } catch let error as HermesError {
            throw error
        } catch let urlError as URLError
            where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw mapNetworkError(error)
        }
        onTransportSuccess?()
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.unexpectedStatus(
                endpoint: L10n.string("文件上传"), status: http.statusCode
            )
        }
        do {
            return try decoder.decode(
                ManagedFileUploadReceipt.self, from: data
            )
        } catch {
            throw HermesError.decodingFailed(endpoint: L10n.string("文件上传"))
        }
    }

    /// §410 实现：请求体在后台流式拼装成临时文件再
    /// 由 upload task 直发——base64 不再整份成串、
    /// JSON 体不再整份成 Data，峰值内存从 ≈3.7× 文
    /// 件大小降到 ≈1×（源字节本身）＋分片缓冲；进
    /// 度/取消/错误口径与 dataURL 版逐项一致（同
    /// delegate 会话、同端点、同回执解码）
    func uploadAttachment(
        config: ServerConfig, path: String, fileName: String,
        data: Data,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ManagedFileUploadReceipt {
        let bodyFile = try await Self.makeUploadBodyFile(
            path: path, fileName: fileName, data: data
        )
        defer {
            try? FileManager.default.removeItem(at: bodyFile)
        }
        var request = URLRequest(
            url: config.endpoint("/api/files/upload")
        )
        request.httpMethod = "POST"
        request.setValue("chat-attachment", forHTTPHeaderField: "X-OneDay-Upload-Purpose")
        request.timeoutInterval = 180
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        let delegate = UploadProgressDelegate(onProgress: onProgress)
        let uploadSession = OneDayHTTPTransport.makeSession(
            timeout: 180,
            waitsForConnectivity: true,
            delegate: delegate
        )
        defer { uploadSession.finishTasksAndInvalidate() }
        let responseData: Data
        let http: HTTPURLResponse
        do {
            let (rawData, response) = try await uploadSession.upload(
                for: request, fromFile: bodyFile
            )
            guard let httpResponse = response as? HTTPURLResponse
            else {
                throw HermesError.unreachable(L10n.string("无响应"))
            }
            responseData = rawData
            http = httpResponse
        } catch let error as HermesError {
            throw error
        } catch let urlError as URLError
            where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw mapNetworkError(error)
        }
        onTransportSuccess?()
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.unexpectedStatus(
                endpoint: L10n.string("文件上传"), status: http.statusCode
            )
        }
        do {
            let receipt = try decoder.decode(ManagedFileUploadReceipt.self, from: responseData)
            if let file = receipt.filePart {
                let digest = await Task.detached(priority: .userInitiated) {
                    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }.value
                guard file.isValid, file.isCatalogFile, file.fileID == digest,
                      file.fileSize == Int64(data.count), let path = receipt.serverPath,
                      FileSendAssembly.catalogPart(for: path)?.fileID == digest else {
                    throw HermesError.decodingFailed(endpoint: L10n.string("文件上传"))
                }
            }
            return receipt
        } catch {
            throw HermesError.decodingFailed(endpoint: L10n.string("文件上传"))
        }
    }

    /// §410：请求体拼装的离主线程入口（钉测与生产共
    /// 用）：独立任务里流式写体，主线只等文件落点
    static func makeUploadBodyFile(
        path: String, fileName: String, data: Data
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try UploadBodyFile.make(
                path: path, fileName: fileName, data: data
            )
        }.value
    }

    /// §410：dataURL 版的 JSON 体离主线程编码——独立
    /// 任务里以新编码器（与共享 encoder 同为默认配
    /// 置）成形，不与共享实例跨线并发
    private static func encodeUploadBodyDetached(
        path: String, dataURL: String
    ) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try JSONEncoder().encode([
                "path": JSONValue.string(path),
                "data_url": JSONValue.string(dataURL),
                "overwrite": JSONValue.bool(true),
            ])
        }.value
    }

    func makeDirectory(config: ServerConfig, path: String) async throws {
        try await sendJSON(
            config: config, path: "/api/files/mkdir", method: "POST",
            endpoint: L10n.string("新建文件夹"),
            body: ["path": .string(path)]
        )
    }

    func systemStats(config: ServerConfig) async throws -> SystemStats {
        try await getJSON(config: config, path: "/api/system/stats", endpoint: L10n.string("系统状态"))
    }
}

/// §237 P7：upload task 的字节进度转发——只把
/// URLSession 实报的已发送/预计总字节折成比例向
/// 外送，不缓存、不估算；预计总量未知（≤0）时报
/// 0，由聚合层峰值口径兜住不后退。
private final class UploadProgressDelegate: NSObject,
    URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else {
            onProgress(0)
            return
        }
        onProgress(
            min(
                1,
                max(
                    0,
                    Double(totalBytesSent)
                        / Double(totalBytesExpectedToSend)
                )
            )
        )
    }
}

/// §452：download 字节进度转发——只把 URLSession
/// 实报的已收/预计字节向外送，不缓存、不估算。回
/// 调在会话队列线程投递：闭包 nonisolated 语义、只
/// 碰本盒的锁内计数与 Sendable 回调（回调隔离铁律）
private final class DownloadProgressDelegate: NSObject,
    URLSessionDataDelegate, @unchecked Sendable {
    private struct ProgressState: Sendable {
        var received: Int64 = 0
        var expected: Int64 = -1
    }

    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let state = OSAllocatedUnfairLock(initialState: ProgressState())

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let expectedLength = response.expectedContentLength
        state.withLock { $0.expected = expectedLength }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        let added = Int64(data.count)
        let snapshot = state.withLock { current -> (Int64, Int64) in
            current.received += added
            return (current.received, current.expected)
        }
        onProgress(snapshot.0, snapshot.1)
    }
}

// MARK: - Kanban（P3 任务薄适配）
//
// 走 9119 dashboard 插件面 /api/plugins/kanban，与其
// 他 /api/* 同一条会话 cookie 通道（performAdmin 的
// 401 重登兜底同样适用）。全部请求带 ?board= 指名
// 专属板（spike 数据隔离口径）；写动作的回执只作参
// 考，生效与否由 KanbanStore 回读确认，不乐观假成功。

extension HermesClient {
    private var kanbanBase: String { "/api/plugins/kanban" }

    private func kanbanQuery(board: String) -> [URLQueryItem] {
        [URLQueryItem(name: "board", value: board)]
    }

    /// kanban 写请求（带 query 版 sendJSON：既有助手
    /// 不支持 query 参数，插件面每条都要带 board）
    private func kanbanSend(
        config: ServerConfig, path: String, method: String, endpoint: String,
        query: [URLQueryItem] = [], body: [String: JSONValue]? = nil
    ) async throws {
        var request = URLRequest(
            url: url(config: config, path: path, query: query)
        )
        request.httpMethod = method
        if let body {
            request.setValue(
                "application/json", forHTTPHeaderField: "Content-Type"
            )
            request.httpBody = try encoder.encode(body)
        }
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
    }

    /// kanban 写请求并解码回执（建卡/催派用）
    private func kanbanSendDecoding<T: Decodable>(
        config: ServerConfig, path: String, method: String, endpoint: String,
        query: [URLQueryItem] = [], body: [String: JSONValue]? = nil
    ) async throws -> T {
        var request = URLRequest(
            url: url(config: config, path: path, query: query)
        )
        request.httpMethod = method
        if let body {
            request.setValue(
                "application/json", forHTTPHeaderField: "Content-Type"
            )
            request.httpBody = try encoder.encode(body)
        }
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: endpoint)
        }
    }

    func kanbanWorkflow(config: ServerConfig) async throws -> KanbanWorkflow {
        try await getJSON(
            config: config, path: "\(kanbanBase)/workflow",
            endpoint: L10n.string("任务系统探针")
        )
    }

    func kanbanBoards(config: ServerConfig) async throws -> [String] {
        let value: JSONValue = try await getJSON(
            config: config, path: "\(kanbanBase)/boards",
            endpoint: L10n.string("任务板清单")
        )
        return KanbanBoardList.slugs(from: value)
    }

    /// 自助开通专属板（2026-12-05 先生拍板方案 A）：
    /// POST /boards 幂等——slug 撞车返回既有板，重复
    /// 调用无副作用；只建 KanbanContract.boardSlug
    /// 这一块专属板，绝不碰用户默认板
    func kanbanCreateBoard(config: ServerConfig) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/boards", method: "POST",
            endpoint: L10n.string("任务板开通"),
            body: ["slug": .string(KanbanContract.boardSlug)]
        )
    }

    func kanbanBoard(
        config: ServerConfig, board: String
    ) async throws -> KanbanBoardSnapshot {
        try await getJSON(
            config: config, path: "\(kanbanBase)/board",
            endpoint: L10n.string("任务板"), query: kanbanQuery(board: board)
        )
    }

    func kanbanTaskDetail(
        config: ServerConfig, board: String, id: String
    ) async throws -> KanbanTaskDetail {
        try await getJSON(
            config: config, path: "\(kanbanBase)/tasks/\(id)",
            endpoint: L10n.string("任务详情"), query: kanbanQuery(board: board)
        )
    }

    func kanbanCreateTask(
        config: ServerConfig, board: String, title: String, body: String,
        idempotencyKey: String
    ) async throws -> KanbanTask {
        var payload: [String: JSONValue] = [
            "title": .string(title),
            "assignee": .string(KanbanContract.defaultAssignee),
            "idempotency_key": .string(idempotencyKey),
        ]
        if !body.isEmpty {
            payload["body"] = .string(body)
        }
        return try await kanbanSendDecoding(
            config: config, path: "\(kanbanBase)/tasks", method: "POST",
            endpoint: L10n.string("任务创建"), query: kanbanQuery(board: board),
            body: payload
        )
    }

    func kanbanCreatePersonalTask(config: ServerConfig, board: String, title: String, body: String,
                                  idempotencyKey: String) async throws -> KanbanTask {
        try await kanbanSendDecoding(
            config: config, path: "\(kanbanBase)/tasks", method: "POST",
            endpoint: L10n.string("创建个人待办"), query: kanbanQuery(board: board),
            body: ["title": .string(title), "body": .string(body), "triage": .bool(true), "idempotency_key": .string(idempotencyKey)]
        )
    }

    func kanbanDispatch(
        config: ServerConfig, board: String
    ) async throws -> KanbanDispatchReceipt {
        try await kanbanSendDecoding(
            config: config, path: "\(kanbanBase)/dispatch", method: "POST",
            endpoint: L10n.string("任务派发"), query: kanbanQuery(board: board)
        )
    }

    func kanbanCompleteTask(config: ServerConfig, board: String, id: String,
                            result: String, summary: String) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)", method: "PATCH",
            endpoint: L10n.string("完成任务"), query: kanbanQuery(board: board),
            body: ["status": .string("done"), "result": .string(result), "summary": .string(summary)]
        )
    }

    func kanbanPatchTaskStatus(
        config: ServerConfig, board: String, id: String, status: String
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)",
            method: "PATCH", endpoint: L10n.string("任务状态更新"),
            query: kanbanQuery(board: board),
            body: ["status": .string(status)]
        )
    }

    func kanbanUpdateTask(
        config: ServerConfig, board: String, id: String,
        title: String, body: String
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)",
            method: "PATCH", endpoint: L10n.string("任务更新"),
            query: kanbanQuery(board: board),
            body: [
                "title": .string(title),
                "body": .string(body),
            ]
        )
    }

    func kanbanAssignTask(
        config: ServerConfig, board: String, id: String, assignee: String
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)",
            method: "PATCH", endpoint: L10n.string("任务指派"),
            query: kanbanQuery(board: board),
            body: ["assignee": .string(assignee)]
        )
    }

    func kanbanDeleteTask(
        config: ServerConfig, board: String, id: String
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)",
            method: "DELETE", endpoint: L10n.string("任务删除"),
            query: kanbanQuery(board: board)
        )
    }

    func kanbanComment(
        config: ServerConfig, board: String, id: String, body: String
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)/comments",
            method: "POST", endpoint: L10n.string("任务答题"),
            query: kanbanQuery(board: board),
            body: [
                "body": .string(body),
                "author": .string(KanbanContract.answerAuthor),
            ]
        )
    }

    func kanbanReclaimTask(
        config: ServerConfig, board: String, id: String
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/tasks/\(id)/reclaim",
            method: "POST", endpoint: L10n.string("任务急停"),
            query: kanbanQuery(board: board),
            body: ["reason": .string("App 停止")]
        )
    }

    func kanbanDecompose(
        config: ServerConfig, board: String, id: String
    ) async throws -> KanbanDecomposeReceipt {
        try await kanbanSendDecoding(
            config: config, path: "\(kanbanBase)/tasks/\(id)/decompose",
            method: "POST", endpoint: L10n.string("拆解任务"),
            query: kanbanQuery(board: board),
            body: [:]
        )
    }

    func kanbanTerminateRun(
        config: ServerConfig, board: String, runID: Int
    ) async throws {
        try await kanbanSend(
            config: config, path: "\(kanbanBase)/runs/\(runID)/terminate",
            method: "POST", endpoint: L10n.string("运行终止"),
            query: kanbanQuery(board: board),
            body: ["reason": .string("App 停止")]
        )
    }
}

// MARK: - 思考摘要（thinking-summary 插件面）
//
// 与 kanban 同一条 dashboard 会话 cookie 通道
// （performAdmin 的 401 重登兜底同样适用）。只读
// 一轮的整理稿；插件缺席/未生成由服务端状态字段
// 表达，客户端一律回落原文、不报错面。

extension HermesClient {
    func thinkingSummary(
        config: ServerConfig, sessionID: String, replyMessageID: Int
    ) async throws -> ThinkingSummaryResponse {
        try await getJSON(
            config: config,
            path: "/api/plugins/thinking-summary/turn",
            endpoint: L10n.string("思考摘要"),
            query: [
                URLQueryItem(name: "session_id", value: sessionID),
                URLQueryItem(
                    name: "reply_message_id",
                    value: String(replyMessageID)
                ),
            ]
        )
    }

    func thinkingLiveTitle(
        config: ServerConfig, sessionID: String, turnID: String
    ) async throws -> ThinkingLiveTitleResponse {
        try await getJSON(
            config: config,
            path: "/api/plugins/thinking-summary/live",
            endpoint: L10n.string("滚动标题"),
            query: [
                URLQueryItem(name: "session_id", value: sessionID),
                URLQueryItem(name: "turn_id", value: turnID),
            ]
        )
    }

    func thinkingLiveTitleCurrent(
        config: ServerConfig, sessionID: String
    ) async throws -> ThinkingLiveTitleResponse {
        try await getJSON(
            config: config,
            path: "/api/plugins/thinking-summary/live/current",
            endpoint: L10n.string("滚动标题"),
            query: [
                URLQueryItem(name: "session_id", value: sessionID),
            ]
        )
    }
}

/// rewind 的定性失败（DESIGN §352）：分类器耗尽/目标
/// 不合法的用户可达结局——与 HermesError 分开，是因
/// 为调用方的回滚文案按此三类分流（太早了/对话有新
/// 变化/busy 已由 HermesError.sessionBusy 承接，不
/// 在此列）。busy 耗尽抛 HermesError.sessionBusy、
/// 其余未定性失败抛 HermesError.unexpectedStatus，
/// 均不在本枚举

struct FileCatalogPage: Decodable, Sendable {
    let data: [Item]
    let nextCursor: Int64?

    enum CodingKeys: String, CodingKey {
        case data
        case nextCursor = "next_cursor"
    }

    struct Item: Decodable, Sendable {
        let part: FilePart
        let createdAt: Double
        let source: String

        private enum CodingKeys: String, CodingKey {
            case createdAt = "created_at"
            case source
        }

        init(from decoder: Decoder) throws {
            part = try FilePart(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            createdAt = try fields.decode(Double.self, forKey: .createdAt)
            source = try fields.decodeIfPresent(String.self, forKey: .source) ?? "agent"
        }
    }
}

extension HermesClientProtocol {
    func fileCatalog(config: ServerConfig, apiKey: String, before: Int64?) async throws -> FileCatalogPage {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("资源库"), status: 404)
    }

    func fileCatalogTicket(config: ServerConfig, apiKey: String, fileID: String) async throws -> FilePart {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("下载"), status: 404)
    }

    func hideCatalogFile(config: ServerConfig, apiKey: String, fileID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("资源库"), status: 404)
    }
}

extension HermesClient {
    func fileCatalog(config: ServerConfig, apiKey: String, before: Int64?) async throws -> FileCatalogPage {
        let endpoint = config.gatewayEndpoint("/api/plugins/oneday/files/catalog")
        var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        if let before { url?.queryItems = [URLQueryItem(name: "before", value: String(before))] }
        return try await fileCatalogJSON(url: url?.url ?? endpoint, apiKey: apiKey, method: "GET")
    }

    func fileCatalogTicket(config: ServerConfig, apiKey: String, fileID: String) async throws -> FilePart {
        let path = try Self.fileCatalogPath(fileID)
        return try await fileCatalogJSON(
            url: config.gatewayEndpoint(path + "/ticket"), apiKey: apiKey, method: "POST"
        )
    }

    func hideCatalogFile(config: ServerConfig, apiKey: String, fileID: String) async throws {
        try await sendJSON(
            config: config, path: Self.fileCatalogPath(fileID), method: "DELETE",
            endpoint: L10n.string("资源库"), bearer: apiKey, gatewaySurface: true
        )
    }

    private static func fileCatalogPath(_ fileID: String) throws -> String {
        guard fileID.utf8.count == 64,
              fileID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw HermesError.unexpectedStatus(endpoint: L10n.string("资源库"), status: 404) }
        return "/api/plugins/oneday/files/catalog/" + fileID
    }

    private func fileCatalogJSON<T: Decodable>(url: URL, apiKey: String, method: String) async throws -> T {
        let endpoint = L10n.string("资源库")
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await dataRequest(request)
        guard http.statusCode == 200 else {
            throw HermesError.fromHTTPResponse(endpoint: endpoint, status: http.statusCode, data: data)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: endpoint)
        }
    }
}
