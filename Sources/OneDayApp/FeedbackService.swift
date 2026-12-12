import Foundation
import OneDayCore
import UIKit

/// 原生意见反馈服务（方案 A：直连 Cloudflare Worker，自动压缩截图与采集脱敏诊断，
/// 并在未配置 Worker 或离线时平滑触发兜底通道）
@MainActor
enum FeedbackService {
    private static var replyAccount: String { "feedback.reply." + ServerStorageScope.shared.activeHash }

    private static func replyKey(create: Bool) -> String? {
        if let key = KeychainStore.read(account: replyAccount) { return key }
        guard create else { return nil }
        KeychainStore.save(UUID().uuidString, account: replyAccount)
        return KeychainStore.read(account: replyAccount)
    }

    private struct Reply: Decodable {
        let id, ticket, message, created_at: String
    }

    static func inboxUpdates() async -> [OverviewNotification]? {
        guard let base = FeedbackEndpointConfig.endpointURL, let key = replyKey(create: false) else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("feedback/replies"))
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(key, forHTTPHeaderField: "X-OneDay-Reply-Key")
        request.setValue(FeedbackEndpointConfig.clientHeader, forHTTPHeaderField: "X-OneDay-Feedback-Token")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let replies = try? JSONDecoder().decode([Reply].self, from: data) else { return nil }
        return replies.map { reply in
            OverviewNotification(id: "feedback:\(reply.id)", kind: "feedback_reply", title: L10n.string("你的反馈有新回复"), body: reply.message, createdAt: reply.created_at, read: false, refId: reply.ticket)
        }
    }
    private struct WorkerResponse: Decodable {
        let ok: Bool?
        let ticket_id: String?
        let error: String?
    }

    /// 采集当前设备的脱敏诊断快照（严格排除服务器地址、API 密钥、密码与对话正文）
    static func collectDiagnostics(appState: AppState) -> FeedbackDiagnosticSnapshot {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let buildNumber = info?["CFBundleVersion"] as? String ?? "0"
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let iosVersion = "iOS \(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
        let deviceModel = hardwareModelIdentifier()
        let localeID = Locale.current.identifier
        let modelLabel: String = {
            if let model = appState.defaultModel, !model.isEmpty {
                return ModelDisplayNames.triggerLabel(for: model)
            }
            return "未选择"
        }()

        let crashes = CrashReportStore.shared.all()
        let crashSummaries = crashes.prefix(3).map { record -> String in
            let exc = record.exceptionType ?? record.terminationNamespace ?? record.kind.rawValue
            let code = record.terminationCode.map { " (\($0))" } ?? ""
            return "\(record.kind.rawValue): \(exc)\(code)"
        }

        // 2026-12-02 改判：摘要不再只取最近 10 条——
        // ChatDiagTrace 本机留存上限就是 20 条（见其
        // cap），摘要与附件都按留存全量取，截断只许
        // 发生在留存口径本身，不许在出口再砍一刀
        let recentTraces = ChatDiagTrace.snapshots

        return FeedbackDiagnosticSnapshot(
            appVersion: shortVersion,
            buildNumber: buildNumber,
            iosVersion: iosVersion,
            deviceModel: deviceModel,
            localeIdentifier: localeID,
            serverConfigured: appState.config != nil,
            activeModelLabel: modelLabel,
            recentCrashCount: crashes.count,
            recentCrashSummaries: crashSummaries,
            recentTraceLines: recentTraces,
            generatedAtISO8601: SharedFormatterPool.shared.formatISO8601()
        )
    }

    /// 崩溃文本渲染用的日期格式（与 CrashReportStore
    /// .exportText 同式，附件与报告面导出同读感）
    private static let crashTextFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    /// 组装诊断全文附件（2026-12-02）：最近 3 份崩溃
    /// 报告的全文＋聊天诊断留痕全量。如实说明：本机
    /// CrashReportStore 存的是过隐私门的结构化记录
    /// （白名单字段＋故障线程顶部符号），没有原始
    /// .ips 文本——此处「全文」即记录的完整渲染
    /// （displayText 全字段），是本机留存的最全形态。
    /// 脱敏落点：崩溃记录构造时已过 CrashReport-
    /// Privacy 门、此处再过同一道 scrub 兜底；留痕
    /// 逐行过 FeedbackDiagnosticSnapshot.scrub（与
    /// 摘要同一道门）。上限与截断明示由 Feedback-
    /// DiagnosticPackage 单源裁决。
    static func collectDiagnosticPackage()
        -> FeedbackDiagnosticPackage.BuildResult
    {
        var entries: [(filename: String, text: String)] = []
        let crashes = CrashReportStore.shared.all()
        for (index, record) in crashes.prefix(3).enumerated() {
            let text = CrashReportPrivacy.scrub(
                record.displayText(dateFormatter: crashTextFormatter)
            )
            entries.append((filename: "crash-\(index + 1).txt", text: text))
        }
        let traces = ChatDiagTrace.snapshots
        if !traces.isEmpty {
            let text = traces
                .map { FeedbackDiagnosticSnapshot.scrub($0) }
                .joined(separator: "\n")
            entries.append((filename: "chat-diag-traces.txt", text: text))
        }
        return FeedbackDiagnosticPackage.build(entries: entries)
    }

    /// 只取附件本体（预览导出/组包外的调用方用）
    static func collectDiagnosticFiles() -> [FeedbackDiagnosticFile] {
        collectDiagnosticPackage().files
    }

    /// 诊断面导出全文（反馈预览 sheet 分享口）：摘要
    /// 正文＋每个附件的全文拼接，与提交附件同源同
    /// 内容——用户在提交前就能把「将要发出的全部」
    /// 完整导出核对，不再只有屏上摘要可复制。
    static func diagnosticsExportText(
        snapshot: FeedbackDiagnosticSnapshot?
    ) -> String {
        var sections: [String] = []
        if let snapshot {
            sections.append(snapshot.formattedPlainText)
        }
        let package = collectDiagnosticPackage()
        for file in package.files {
            if let text = file.decodedText {
                sections.append("—— 附件 \(file.filename) ——\n\(text)")
            }
        }
        if !package.omittedFilenames.isEmpty {
            sections.append(
                "以下诊断文件因体积上限未随反馈附上："
                    + package.omittedFilenames.joined(separator: "、")
            )
        }
        return sections.isEmpty
            ? "暂无诊断信息"
            : sections.joined(separator: "\n\n")
    }

    /// 将用户选择的截图压缩至合适尺寸与体积（最长边 ≤ 1280pt，JPEG 0.72），避免 Worker 请求过大
    static func encodeScreenshots(_ images: [UIImage]) -> [FeedbackImageAttachment] {
        images.prefix(3).enumerated().compactMap { index, image in
            let resized = downscaleIfNeeded(image, maxEdge: 1280)
            guard let data = resized.jpegData(compressionQuality: 0.72) else { return nil }
            return FeedbackImageAttachment(
                filename: "screenshot-\(index + 1).jpg",
                mimeType: "image/jpeg",
                base64Data: data.base64EncodedString()
            )
        }
    }

    /// 组装可复制或邮件发送的纯文本反馈摘要。
    /// `includesDiagnosticFiles` 为真（邮件兜底真带了
    /// 全文附件）时，正文在摘要后加一句指路——摘要
    /// 只是索引，全文在附件里；复制兜底没带附件，
    /// 不许写这句假指路。
    static func buildPlainTextReport(
        category: FeedbackCategory,
        message: String,
        contact: String?,
        diagnostics: FeedbackDiagnosticSnapshot?,
        includesDiagnosticFiles: Bool = false,
        omittedDiagnosticFilenames: [String] = []
    ) -> String {
        var sections: [String] = [
            "【\(L10n.string("有天反馈"))】\(category.title)",
            "",
            message.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        if let contact, !contact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("")
            sections.append("联系方式：\(contact.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if let diagnostics {
            sections.append("")
            sections.append("—— 脱敏诊断信息 ——")
            sections.append(diagnostics.formattedPlainText)
            if includesDiagnosticFiles {
                sections.append("")
                sections.append("完整日志见附件（崩溃报告全文与聊天诊断留痕全文）。")
            }
            if !omittedDiagnosticFilenames.isEmpty {
                // 正文索引明示未附名单（2026-12-02 组包
                // 约束）：装不下的文件不许无声消失，读
                // 者须知道少了什么、去哪儿补看全文
                sections.append("")
                sections.append(
                    "以下诊断文件因体积上限未附："
                        + omittedDiagnosticFilenames.joined(separator: "、")
                        + "（可在 App 内对应诊断面导出全文）。"
                )
            }
        }
        return sections.joined(separator: "\n")
    }

    /// 提交反馈至 Cloudflare Worker（2026-12-02 幂等）：
    /// 先生成客户端提交 id 并**先落留底**（pending），
    /// 再发送；回执丢失/超时不直接报死——按提交 id 查
    /// 一次服务端，查到已收即转正，查不到落「未确认
    /// 送达」保留同 id 重发（Worker 按 id 去重，重发
    /// 不会双单）。端点未配置时什么都没发出、不留底，
    /// 仍走原兜底口径
    static func submit(
        category: FeedbackCategory,
        message: String,
        contact: String?,
        includeDiagnostics: Bool,
        screenshots: [UIImage],
        appState: AppState
    ) async -> FeedbackSubmissionResult {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContact = contact?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalContact = (trimmedContact?.isEmpty == false) ? trimmedContact : nil
        let diagnostics = includeDiagnostics ? collectDiagnostics(appState: appState) : nil

        guard let endpointURL = FeedbackEndpointConfig.endpointURL else {
            return .fallbackRequired(
                reason: "尚未配置云端反馈接收地址，可直接通过系统邮件或 GitHub 提交，或先复制脱敏报告。"
            )
        }

        let clientSubmissionID = UUID().uuidString
        let attachments = encodeScreenshots(screenshots)
        let diagnosticFiles = includeDiagnostics
            ? collectDiagnosticPackage().files
            : []
        let payload = FeedbackSubmissionPayload(
            category: category,
            message: trimmedMessage,
            contact: finalContact,
            diagnostics: diagnostics,
            screenshots: attachments,
            diagnosticFiles: diagnosticFiles,
            clientSubmissionID: clientSubmissionID,
            submittedAt: SharedFormatterPool.shared.formatISO8601()
        )

        // 先留底后发送：工单号先占位，条目 id＝客户端
        // 提交 id（确认换真号时 id 不变，状态流转靠它）
        let pendingEntry = FeedbackHistoryEntry(
            ticketID: fallbackTicketID(),
            category: category,
            excerpt: String(trimmedMessage.prefix(64)),
            includedDiagnostics: includeDiagnostics,
            screenshotCount: attachments.count,
            id: clientSubmissionID,
            clientSubmissionID: clientSubmissionID,
            submissionState: .pending,
            resendMessage: trimmedMessage,
            resendContact: finalContact
        )
        FeedbackHistoryStore.upsert(pendingEntry)

        return await deliver(
            payload: payload, entry: pendingEntry, endpointURL: endpointURL
        )
    }

    /// 同 id 重发（帮助页「未确认送达」条目的一键重
    /// 发）：载荷重建——正文/联系方式取留底原文，诊
    /// 断按当前状态重新采集（留痕本就讲时效）；截图
    /// 不重发（原提交若已达，截图已在服务端；若未
    /// 达，正文与诊断足以成单）。提交 id 与原单相同，
    /// Worker 去重保证不双单
    static func resend(
        entry: FeedbackHistoryEntry,
        appState: AppState
    ) async -> FeedbackSubmissionResult {
        guard let clientSubmissionID = entry.clientSubmissionID,
              let message = entry.resendMessage
        else {
            return .fallbackRequired(reason: "这条记录缺少重发所需的信息，无法重发。")
        }
        guard let endpointURL = FeedbackEndpointConfig.endpointURL else {
            return .fallbackRequired(
                reason: "尚未配置云端反馈接收地址，可直接通过系统邮件或 GitHub 提交，或先复制脱敏报告。"
            )
        }
        let diagnostics = entry.includedDiagnostics
            ? collectDiagnostics(appState: appState)
            : nil
        let diagnosticFiles = entry.includedDiagnostics
            ? collectDiagnosticPackage().files
            : []
        let payload = FeedbackSubmissionPayload(
            category: entry.category,
            message: message,
            contact: entry.resendContact,
            diagnostics: diagnostics,
            screenshots: [],
            diagnosticFiles: diagnosticFiles,
            clientSubmissionID: clientSubmissionID,
            submittedAt: SharedFormatterPool.shared.formatISO8601()
        )
        var pending = entry
        pending.submissionState = .pending
        FeedbackHistoryStore.upsert(pending)
        return await deliver(
            payload: payload, entry: pending, endpointURL: endpointURL
        )
    }

    /// 发送＋对账＋留底流转（submit 与 resend 共用）：
    /// 尝试结果三分（回执/明确拒绝/未知），未知或回
    /// 执没带工单号时按客户端提交 id 查一次，判定全
    /// 在 FeedbackDeliveryReconcile（纯函数可测）
    private static func deliver(
        payload: FeedbackSubmissionPayload,
        entry: FeedbackHistoryEntry,
        endpointURL: URL
    ) async -> FeedbackSubmissionResult {
        guard let clientSubmissionID = entry.clientSubmissionID else {
            return .fallbackRequired(reason: "这条记录缺少提交 id，无法确认送达。")
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue(replyKey(create: true), forHTTPHeaderField: "X-OneDay-Reply-Key")
        request.timeoutInterval = 18
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("OneDay-iOS", forHTTPHeaderField: "X-OneDay-Client")
        if let token = FeedbackEndpointConfig.clientHeader {
            request.setValue(token, forHTTPHeaderField: "X-OneDay-Feedback-Token")
        }

        let attempt: FeedbackDeliveryReconcile.Attempt
        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                // 非 HTTP 响应：无从定性，按结果未知对账
                return await reconcile(
                    attempt: .unknown, entry: entry,
                    clientSubmissionID: clientSubmissionID,
                    endpointURL: endpointURL
                )
            }
            let decoded = try? JSONDecoder().decode(WorkerResponse.self, from: data)
            if (200...299).contains(http.statusCode) {
                let ticketID = decoded?.ticket_id?.isEmpty == false
                    ? decoded!.ticket_id!
                    : nil
                attempt = .responded(ticketID: ticketID)
            } else if (400...499).contains(http.statusCode) {
                // 4xx＝服务端明确没建单（校验/鉴权），
                // 留底不该留、按原口径报原因走兜底
                let errMsg = decoded?.error ?? "服务返回状态码 \(http.statusCode)"
                attempt = .rejected(
                    reason: "提交未成功（\(errMsg)），你可以重试或使用下方备用方式。"
                )
            } else {
                attempt = .unknown
            }
        } catch {
            // 超时/断网：回执可能在半路丢了、工单可能
            // 已经建成——不当失败，先对账再定性
            attempt = .unknown
        }
        return await reconcile(
            attempt: attempt, entry: entry,
            clientSubmissionID: clientSubmissionID,
            endpointURL: endpointURL
        )
    }

    /// 对账与留底流转：需要时按客户端提交 id 查一次
    /// 服务端（命中还带回工单当前状态），再按判定表
    /// 落三条出口——转正／删留底走兜底／标未确认
    private static func reconcile(
        attempt: FeedbackDeliveryReconcile.Attempt,
        entry: FeedbackHistoryEntry,
        clientSubmissionID: String,
        endpointURL: URL
    ) async -> FeedbackSubmissionResult {
        var lookup: FeedbackDeliveryReconcile.Lookup = .failed
        var resolvedStatus: FeedbackTicketStatus?
        let needsLookup: Bool
        switch attempt {
        case .responded(let ticketID): needsLookup = ticketID == nil
        case .rejected: needsLookup = false
        case .unknown: needsLookup = true
        }
        if needsLookup {
            switch await FeedbackStatusClient.fetchByClientID(
                clientSubmissionID: clientSubmissionID, baseURL: endpointURL
            ) {
            case .found(let resolution):
                lookup = .found(ticketID: resolution.ticketID)
                resolvedStatus = resolution.status
            case .notFound:
                lookup = .notFound
            case .failed:
                lookup = .failed
            }
        }

        switch FeedbackDeliveryReconcile.decide(attempt: attempt, lookup: lookup) {
        case .confirmed(let ticketID):
            var confirmed = entry
            confirmed.ticketID = ticketID
            confirmed.submissionState = .confirmed
            if let resolvedStatus { confirmed.lastStatus = resolvedStatus }
            FeedbackHistoryStore.upsert(confirmed)
            return .submitted(ticketID: ticketID)
        case .removeAndFallback(let reason):
            FeedbackHistoryStore.remove(id: entry.id)
            return .fallbackRequired(reason: reason)
        case .unconfirmed:
            var unconfirmed = entry
            unconfirmed.submissionState = .unconfirmed
            FeedbackHistoryStore.upsert(unconfirmed)
            return .unconfirmed(clientSubmissionID: clientSubmissionID)
        }
    }

    private static func fallbackTicketID() -> String {
        let suffix = String(UUID().uuidString.prefix(6)).uppercased()
        return "OD-\(suffix)"
    }

    private static func hardwareModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    private static func downscaleIfNeeded(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxEdge, longest > 0 else { return image }
        let ratio = maxEdge / longest
        let targetSize = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
