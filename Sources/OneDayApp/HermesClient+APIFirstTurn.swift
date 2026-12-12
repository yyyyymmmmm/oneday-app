import Foundation
import OneDayCore

/// API 边首轮客户端（2026-12-12 主线续用治本）：只读
/// 存量会话 canonical 吃 session_read_only 时，用户本条
/// 消息经插件代理走已鉴权 HTTP API 边同 id 发首轮。
/// 鉴权形态实证：dashboard cookie 打
/// /api/sessions/{id}/chat/stream 回 405（dashboard 不
/// 代理网关 API 边）、cookie/AT 打网关 8642 回 401
/// （AT 不是网关 Bearer）、公网 /api 落 dashboard、
/// /v1 落网关——App 可达形态只有插件路由
/// POST /api/plugins/oneday/sessions/{id}/chat/stream
/// （dashboard 鉴权门之后、cookie 鉴权，网关钥匙只在
/// 服务端）。本口纯 cookie、绝不带 Bearer（S7 同病）。
extension HermesClient {
    /// 首轮流式事件流。message 为文本或多模态部件数组
    /// （JSONValue 形态由调用方拼：图片走 image_url
    /// data URL、文件走 @file: 引用进文本）。
    /// submissionID 为账本幂等键：插件侧同键完成回放
    /// 终文、在跑 409（duplicate_in_flight 以
    /// unexpectedStatus 409 抛出，调用方停泊重试）。
    func apiFirstTurnStream(
        config: ServerConfig,
        sessionID: String,
        submissionID: String,
        message: JSONValue,
        model: String?,
        provider: String?
    ) -> AsyncThrowingStream<APIFirstTurnEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var body: [String: JSONValue] = [
                        "message": message,
                        "submission_id": .string(submissionID),
                    ]
                    if let model, !model.isEmpty {
                        body["model"] = .string(model)
                    }
                    if let provider, !provider.isEmpty {
                        body["provider"] = .string(provider)
                    }
                    let path = "/api/plugins/oneday/sessions/"
                        + sessionID + "/chat/stream"
                    var request = URLRequest(
                        url: config.endpoint(path))
                    request.httpMethod = "POST"
                    request.timeoutInterval = 900
                    request.setValue(
                        "application/json",
                        forHTTPHeaderField: "Content-Type")
                    request.setValue(
                        "text/event-stream",
                        forHTTPHeaderField: "Accept")
                    request.httpBody = try encoder.encode(body)
                    let (bytes, response) = try await streamSession
                        .bytes(for: request)
                    guard let http = response as? HTTPURLResponse
                    else {
                        throw HermesError.unreachable(
                            L10n.string("网络错误"))
                    }
                    guard (200...299).contains(http.statusCode)
                    else {
                        var data = Data()
                        for try await byte in bytes {
                            data.append(byte)
                            if data.count > 8192 { break }
                        }
                        throw HermesError.fromHTTPResponse(
                            endpoint: "sessions.firstTurn",
                            status: http.statusCode,
                            data: data,
                            retryAfterSeconds: nil)
                    }
                    // 受理即清（2026-12-12 结束时序专
                    // 题）：HTTP 200 建流＝服务端已受理
                    // 本条（插件 claim 后才建流），同
                    // HQ prompt.submit ack 清 Sending…
                    // 口径。旧口径等首个 SSE 帧，代理
                    // 缓冲/工具轮无正文帧时「发送中」
                    // 挂满整轮（先生 ZIP 条 101 秒实证）
                    continuation.yield(.accepted(reasoning: false))
                    var eventName = ""
                    var dataLines: [String] = []
                    func flushFrame() {
                        guard !dataLines.isEmpty else { return }
                        let parsed = APIFirstTurnSSE.parse(
                            event: eventName,
                            data: dataLines.joined(separator: "\n"))
                        if parsed != .ignored {
                            continuation.yield(parsed)
                        }
                        eventName = ""
                        dataLines = []
                    }
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            flushFrame()
                        } else if line.hasPrefix("event:") {
                            eventName = String(
                                line.dropFirst(6))
                                .trimmingCharacters(
                                    in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            dataLines.append(
                                String(line.dropFirst(5))
                                    .trimmingCharacters(
                                        in: .whitespaces))
                        }
                    }
                    flushFrame()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: mapNetworkError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
