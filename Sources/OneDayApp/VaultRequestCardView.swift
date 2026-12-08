import OneDayCore
import OneDayDesign
import SwiftUI

/// Chat credential requests write to the current Hermes instance. A Box API key
/// follows the same verified provider binding as the cloud computer setup screen.
struct VaultRequestCardView: View {
    @Environment(AppState.self) private var appState

    private let initialBlock: MessageVaultRequest?
    private let requestID: String
    private let onFulfilled: ((_ service: String, _ envKeys: [String]) -> Void)?

    @State private var resolvedBlock: MessageVaultRequest?
    @State private var phase: Phase
    @State private var showSheet = false
    @State private var fieldValues: [String: String] = [:]
    @State private var revealedFields: Set<String> = []
    @State private var canReuseBoxCredential = false
    @State private var saveToVault = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    enum Phase: Equatable {
        case loading
        case pending
        case fulfilled(String)
        case rejected
        case expired
        case gone
    }

    init(
        block: MessageVaultRequest,
        onFulfilled: ((_ service: String, _ envKeys: [String]) -> Void)? = nil
    ) {
        self.initialBlock = block
        self.requestID = block.requestID
        self.onFulfilled = onFulfilled
        self._resolvedBlock = State(initialValue: block)
        self._phase = State(initialValue: Self.phaseFor(status: block.status))
    }

    init(
        requestID: String,
        onFulfilled: ((_ service: String, _ envKeys: [String]) -> Void)? = nil
    ) {
        self.initialBlock = nil
        self.requestID = requestID
        self.onFulfilled = onFulfilled
        self._resolvedBlock = State(initialValue: nil)
        self._phase = State(initialValue: .loading)
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取安全凭证请求…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
                }

            case .gone:
                statusCard(
                    symbol: "lock.slash",
                    color: DesignTokens.secondaryText,
                    title: goneStatusTitle
                )

            case .fulfilled:
                // 已保存仍可改：AI 登录失败打回重填时，从这里
                // 重开填写框覆盖写入（同键覆写，不产生副本）
                statusCard(
                    symbol: "checkmark.shield.fill",
                    color: DesignTokens.success,
                    title: "安全存储",
                    subtitle: resolvedBlock.map(Self.receiptSubtitle(for:)),
                    actionTitle: resolvedBlock == nil ? nil : "修改",
                    action: {
                        Haptics.selection()
                        showSheet = true
                    }
                )

            case .rejected:
                statusCard(
                    symbol: "xmark.circle.fill",
                    color: DesignTokens.secondaryText,
                    title: "已拒绝提供凭据"
                )

            case .expired:
                statusCard(
                    symbol: "clock.fill",
                    color: DesignTokens.warning,
                    title: "凭据请求已过期"
                )

            case .pending:
                if let block = resolvedBlock {
                    pendingTeaser(block)
                } else {
                    // 无元数据时不许留空气隙——回落加载态
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取安全凭证请求…")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
                    }
                }
            }
        }
        .task(id: requestID) {
            if let block = initialBlock {
                VaultRequestStatusStore.shared.record(
                    id: requestID, .loaded(block)
                )
            } else {
                await fetchRequestStatus()
            }
        }
        .blurScaleSheet(isPresented: $showSheet, detent: .large) {
            if let block = resolvedBlock {
                VaultCredentialSheet(
                    request: block,
                    fieldValues: $fieldValues,
                    revealedFields: $revealedFields,
                    saveToVault: $saveToVault,
                    isBoxRequest: Self.boxKeyField(block, markerID: requestID) != nil,
                    reuseBoxKey: canReuseBoxCredential ? {
                        Task {
                            if await submit(request: block, decision: "reuse") { showSheet = false }
                        }
                    } : nil,
                    isSubmitting: isSubmitting,
                    errorMessage: errorMessage,
                    onCancel: {
                        errorMessage = nil
                        showSheet = false
                    },
                    onEnter: {
                        Task {
                            // 以本次提交结果定去留：已保存卡重填失
                            // 败时 phase 仍是 fulfilled，不许据此误关
                            if await submit(request: block, decision: "fulfill") {
                                showSheet = false
                            }
                        }
                    }
                )
                .task(id: block.requestID) {
                    canReuseBoxCredential = false
                    guard Self.boxKeyField(block, markerID: requestID) != nil, let config = appState.config else { return }
                    canReuseBoxCredential = (try? await CompanionFrontClient().hasSavedBoxCredential(config: config)) == true
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: showSheet) { _, open in
            if open {
                seedDefaultFields()
                errorMessage = nil
            }
        }
    }

    // MARK: - 行内呈现

    /// 硬闸文案：404＝号不存在（常见于模型瞎写标记）；
    /// 其他失败＝通用已处理/过期
    private var goneStatusTitle: String {
        switch VaultRequestStatusStore.shared.result(for: requestID) {
        case .missing:
            return "找不到该凭据请求"
        case .failed:
            return "凭据请求暂时无法读取"
        default:
            return "凭据请求已处理或已过期"
        }
    }

    private func statusCard(
        symbol: String, color: Color, title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil, action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color.opacity(0.12))
                Image(systemName: symbol)
                    .font(DesignTokens.cardTitle.weight(.semibold))
                    .foregroundStyle(color)
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                } else if let block = resolvedBlock {
                    Text(Self.loginSubtitle(for: block))
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(DesignTokens.cardSurface, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("修改凭据")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
        }
    }

    /// 精简预览卡：点「添加」再开底栏填密
    private func pendingTeaser(_ request: MessageVaultRequest) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DesignTokens.highlightWhite.opacity(0.18))
                Image(systemName: "lock.shield.fill")
                    .font(DesignTokens.cardTitle.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text("安全存储")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                Text(Self.loginSubtitle(for: request))
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.onAccent.opacity(0.78))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            Button {
                Haptics.selection()
                showSheet = true
            } label: {
                Text("添加")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(DesignTokens.highlightWhite, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.12, green: 0.38, blue: 0.34),
                            Color(red: 0.08, green: 0.28, blue: 0.26),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
    }

    // MARK: - 字段与提交

    private func seedDefaultFields() {
        guard let request = resolvedBlock else { return }
        for field in request.fields where fieldValues[field] == nil {
            fieldValues[field] = ""
        }
    }

    private func canFulfill(_ request: MessageVaultRequest) -> Bool {
        request.fields.allSatisfy { field in
            !(fieldValues[field]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    /// 回执卡副行（§3.3 定稿）：「登录信息已保存 · 域名」——
    /// 域名只取标记原文（service/domain），英文标识原样
    /// 呈现、不编造品牌名；env 键名绝不上卡面
    static func receiptSubtitle(for request: MessageVaultRequest) -> String {
        let saved = L10n.string("登录信息已保存")
        let host = displayHost(for: request)
        if host.isEmpty { return saved }
        return "\(saved) · \(host)"
    }

    /// 回执卡字段行：字段以中文名呈现（账号、密码
    /// ……），只出字段类别、不出 env 键名；无字段
    /// 不出行
    static func fieldsLine(for request: MessageVaultRequest) -> String? {
        guard !request.fields.isEmpty else { return nil }
        return request.fields
            .map(fieldDisplayName(for:))
            .joined(separator: "、")
    }

    static func fieldDisplayName(for field: String) -> String {
        switch field.lowercased() {
        case "username", "user", "account": return "账号"
        case "email": return "邮箱"
        case "password", "pass", "pwd": return "密码"
        case "api_key", "apikey": return "API 密钥"
        case "token", "access_token": return "访问令牌"
        case "secret", "api_secret", "client_secret": return "密钥"
        case "client_id": return "客户端 ID"
        case "otp", "totp", "code": return "验证码"
        default: return field
        }
    }

    static func loginSubtitle(for request: MessageVaultRequest) -> String {
        let host = displayHost(for: request)
        if host.isEmpty {
            return request.service.isEmpty ? "请求安全凭证" : "登录 \(request.service)"
        }
        return "登录 \(host)"
    }

    static func displayHost(for request: MessageVaultRequest) -> String {
        let raw = request.domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty { return stripScheme(raw) }
        let service = request.service.trimmingCharacters(in: .whitespacesAndNewlines)
        if service.contains(".") { return stripScheme(service) }
        return service
    }

    static func displayURL(for request: MessageVaultRequest) -> String {
        let host = displayHost(for: request)
        guard !host.isEmpty else { return "" }
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return host
        }
        return "https://\(host)"
    }

    private static func stripScheme(_ value: String) -> String {
        var s = value
        for prefix in ["https://", "http://"] {
            if s.lowercased().hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
            }
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func isSecretField(_ field: String) -> Bool {
        let lower = field.lowercased()
        if ["username", "user", "email", "account", "host", "url", "domain", "endpoint", "client_id"].contains(lower) {
            return false
        }
        return true
    }

    static func placeholder(for field: String) -> String {
        switch field.lowercased() {
        case "password", "pass", "pwd": return "密码"
        case "username", "user", "account": return "账号或邮箱"
        case "email": return "账号或邮箱"
        case "api_key", "apikey": return "API Key"
        case "token", "access_token": return "访问令牌"
        case "secret", "api_secret", "client_secret": return "密钥"
        case "client_id": return "Client ID"
        case "otp", "totp", "code": return "验证码"
        default: return field
        }
    }

    private static func phaseFor(status: String) -> Phase {
        switch status.lowercased() {
        case "pending": return .pending
        case "fulfilled", "submitted": return .fulfilled("")
        case "rejected", "denied": return .rejected
        case "expired": return .expired
        default: return .gone
        }
    }

    /// 凭据提交成功通知（仅含环境变量名，绝不携带明文密码）
    static let vaultFulfilledNotification = Notification.Name("OneDayVaultCredentialFulfilled")

    private func fulfilledDefaultsKey(for id: String, config: ServerConfig) -> String {
        let owner = config.localAccountID(gatewayKey: KeychainStore.read(account: CredentialKey.apiKey) ?? "")
        return "native.vreq.fulfilled.\(owner).\(id)"
    }

    nonisolated static func boxKeyField(_ request: MessageVaultRequest, markerID: String) -> String? {
        guard request.fields.count == 1, let field = request.fields.first else { return nil }
        let prefix = VaultRequestMarker.parseInlinePayload(markerID)?.envPrefix?.uppercased()
        let service = request.service.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let domain = request.domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedDomain = ["box.simular.ai", "mcp.box.simular.ai"]
        let host = URLComponents(string: domain.contains("://") ? domain : "https://" + domain)?.host
        // A login/password for a website running inside the desktop stays a website credential.
        guard domain.isEmpty || expectedDomain.contains(host ?? "") else { return nil }
        let namedProvider = ["simular box", "simular_box", "simular-box"].contains(service)
        guard namedProvider || expectedDomain.contains(host ?? "") || ["MCP_BOX", "MCP_BOX_API_KEY"].contains(prefix ?? "") else { return nil }
        return ["api_key", "apikey", "key", "token", "mcp_box_api_key"].contains(field.lowercased()) ? field : nil
    }

    private static func envPrefix(for request: MessageVaultRequest) -> String {
        let raw = !request.service.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? request.service
            : request.domain
        let cleaned = raw
            .uppercased()
            .map { ($0.isLetter || $0.isNumber) ? $0 : Character("_") }
        let collapsed = String(cleaned)
            .split(separator: "_", omittingEmptySubsequences: true)
            .joined(separator: "_")
        return collapsed.isEmpty ? "ONEDAY_SECRET" : collapsed
    }

    private static func envKey(prefix: String, field: String) -> String {
        let f = field
            .uppercased()
            .map { ($0.isLetter || $0.isNumber) ? $0 : Character("_") }
        let cleanField = String(f)
            .split(separator: "_", omittingEmptySubsequences: true)
            .joined(separator: "_")
        if cleanField.isEmpty { return prefix }
        if prefix.hasSuffix("_\(cleanField)") || prefix == cleanField {
            return prefix
        }
        return "\(prefix)_\(cleanField)"
    }

    /// 纯原生解析凭据请求：零 `/v1/vault/requests/*` 404 调用
    private func fetchRequestStatus() async {
        guard let config = appState.config else { return }
        // 1. 优先解析纯原生自包含 JSON 标记 `[[vreq:{...}]]`
        if let inline = VaultRequestMarker.parseInlinePayload(requestID) {
            let effectiveID = inline.id ?? requestID
            let fields = (inline.fields?.isEmpty == false)
                ? inline.fields!
                : ["username", "password"]
            let block = MessageVaultRequest(
                requestID: effectiveID,
                service: inline.service.isEmpty ? "安全凭证" : inline.service,
                domain: inline.domain ?? "",
                reason: inline.reason ?? "",
                fields: fields,
                status: "pending"
            )
            resolvedBlock = block
            if let savedRef = UserDefaults.standard.string(
                forKey: fulfilledDefaultsKey(for: effectiveID, config: config)
            ), !savedRef.isEmpty {
                phase = .fulfilled(savedRef)
            } else {
                phase = .pending
            }
            VaultRequestStatusStore.shared.record(id: requestID, .loaded(block))
            return
        }

        // 2. 兼容历史消息中的旧标记 `[[vreq:vreq_...]]`：本地状态回读或直接开放安全录入
        if let savedRef = UserDefaults.standard.string(
            forKey: fulfilledDefaultsKey(for: requestID, config: config)
        ), !savedRef.isEmpty {
            let block = MessageVaultRequest(
                requestID: requestID,
                service: "安全凭证",
                domain: "",
                reason: "",
                fields: ["username", "password"],
                status: "fulfilled"
            )
            resolvedBlock = block
            phase = .fulfilled(savedRef)
            VaultRequestStatusStore.shared.record(id: requestID, .loaded(block))
            return
        }

        let fallbackBlock = MessageVaultRequest(
            requestID: requestID,
            service: "安全凭证",
            domain: "",
            reason: "通过 Hermes 原生环境变量安全写入",
            fields: ["username", "password"],
            status: "pending"
        )
        resolvedBlock = fallbackBlock
        phase = .pending
        VaultRequestStatusStore.shared.record(id: requestID, .loaded(fallbackBlock))
    }

    /// 纯原生提交：直接写入 Hermes 原生 `PUT /api/env`（~/.hermes/.env），可选镜像至 iOS Keychain，
    /// 立刻清空内存明文，绝不把任何明文密码写入聊天记录。
    @discardableResult
    private func submit(request: MessageVaultRequest, decision: String) async -> Bool {
        guard decision != "fulfill" || canFulfill(request) else {
            errorMessage = L10n.string("请填写完整凭证。")
            return false
        }
        guard let config = appState.config else {
            errorMessage = L10n.string("当前未连接到 Hermes 服务器。")
            return false
        }
        let generation = appState.accountGeneration
        let owner = config.localAccountID(gatewayKey: KeychainStore.read(account: CredentialKey.apiKey) ?? "")
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        if decision != "fulfill" && decision != "reuse" {
            fieldValues = [:]
            revealedFields = []
            phase = .rejected
            return true
        }

        let trimmedValues = fieldValues.mapValues {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let field = Self.boxKeyField(request, markerID: requestID) {
            do {
                let key = try await CompanionFrontClient().bindBox(
                    config: config, key: decision == "reuse" ? nil : trimmedValues[field]
                )
                guard generation == appState.accountGeneration, config == appState.config else { return false }
                finish(request: request, keys: [key], config: config)
                return true
            } catch {
                errorMessage = (error as? OneDayBridgeError)?.userFacingText
                    ?? "Hermes 未能验证云电脑工具，请检查连接后重试。"
                return false
            }
        }
        guard decision == "fulfill" else { return false }
        let inlinePrefix = VaultRequestMarker.parseInlinePayload(requestID)?.envPrefix?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (inlinePrefix?.isEmpty == false)
            ? inlinePrefix!.uppercased()
            : Self.envPrefix(for: request)

        // 本次要写的 (envKey, value) 全集先定死，写
        // 与核都对着这一份，不许写一半核一半
        var intended: [(envKey: String, value: String)] = []
        for field in request.fields {
            guard let val = trimmedValues[field], !val.isEmpty else { continue }
            intended.append((Self.envKey(prefix: prefix, field: field), val))
        }

        // 逐字段写：单字段失败不中断其余字段——旧形
        // 态串行 throw 中断，最后一字段回执丢失时呈
        // 现失败而实际已写全，部分写成也只有一句通
        // 用错误（审计 9c）。写完统一回读对账定性。
        for item in intended {
            // 单字段写失败不中断、不在此定性：回执
            // 丢失时这一笔可能其实已落值，统一交回
            // 读对账判
            guard generation == appState.accountGeneration else { return false }
            _ = try? await appState.performAdmin { client, config in
                try await client.setEnvVar(
                    config: config, key: item.envKey, value: item.value
                )
            }
        }

        // 写后回读（审计 9c）：GET /api/env 核存在
        // 性＋脱敏指纹；目录里没有的键走 reveal 单
        // 键兜底。明文只在内存比对，不回显、不入
        // 日志。回读不一致按未确认处理并留痕，不
        // 许冒充已 fulfilled。
        guard generation == appState.accountGeneration else { return false }
        let entries = try? await appState.performAdmin { client, config in
            try await client.envVars(config: config)
        }
        var verifiedKeys: [String] = []
        var mismatchKeys: [String] = []
        var unconfirmedKeys: [String] = []
        for item in intended {
            guard generation == appState.accountGeneration else { return false }
            switch await verifyEnvKey(
                item.envKey, value: item.value, entries: entries
            ) {
            case .verified:
                verifiedKeys.append(item.envKey)
            case .mismatch:
                mismatchKeys.append(item.envKey)
            case .unconfirmed:
                unconfirmedKeys.append(item.envKey)
            }
        }

        // 已核实的键先镜像进 Keychain（与服务端已
        // 落值一致）；未核实的保留输入待重试
        guard generation == appState.accountGeneration else { return false }
        if saveToVault {
            for item in intended where verifiedKeys.contains(item.envKey) {
                KeychainStore.save(item.value, account: "vault.\(owner).\(item.envKey)")
            }
        }

        guard mismatchKeys.isEmpty, unconfirmedKeys.isEmpty else {
            ChatDiagTrace.record(
                "vault_readback request=\(request.requestID) "
                    + "verified=\(verifiedKeys.count) "
                    + "mismatch=\(mismatchKeys.joined(separator: ",")) "
                    + "unconfirmed=\(unconfirmedKeys.joined(separator: ","))"
            )
            var lines: [String] = []
            if !verifiedKeys.isEmpty {
                lines.append("已写入并核对：\(verifiedKeys.joined(separator: "、"))")
            }
            if !mismatchKeys.isEmpty {
                lines.append("回读对不上：\(mismatchKeys.joined(separator: "、"))")
            }
            if !unconfirmedKeys.isEmpty {
                lines.append("没核到（可能已写入）：\(unconfirmedKeys.joined(separator: "、"))")
            }
            errorMessage = L10n.format("凭证写入未全部确认。%@。", lines.joined(separator: "；"))
                + "请核对后重试，重复写入同一值不会产生副本。"
            return false
        }

        // 全核过才算 fulfilled（本地标记也只在此时
        // 落）：立刻清空内存明文
        guard generation == appState.accountGeneration, config == appState.config else { return false }
        finish(request: request, keys: verifiedKeys, config: config)
        return true
    }

    private func finish(request: MessageVaultRequest, keys writtenKeys: [String], config: ServerConfig) {
        fieldValues = [:]
        revealedFields = []
        let ref = writtenKeys.joined(separator: ", ")
        UserDefaults.standard.set(
            ref, forKey: fulfilledDefaultsKey(for: request.requestID, config: config)
        )
        phase = .fulfilled(ref)
        Haptics.success()
        NotificationCenter.default.post(
            name: Self.vaultFulfilledNotification,
            object: nil,
            userInfo: [
                "requestID": request.requestID,
                "service": request.service,
                "envKeys": writtenKeys,
            ]
        )
        if !writtenKeys.isEmpty {
            onFulfilled?(request.service, writtenKeys)
        }
    }

    /// 单键回读定性（本地三态：Core 的 KeyState 只
    /// 管目录核对，reveal 兜底与「两路都断＝未确
    /// 认」在本层收口）
    private enum EnvKeyVerification {
        case verified
        case mismatch
        case unconfirmed
    }

    private func verifyEnvKey(
        _ envKey: String, value: String, entries: [EnvVarEntry]?
    ) async -> EnvKeyVerification {
        if let entries {
            switch EnvWriteReadback.assess(
                key: envKey, value: value, entries: entries
            ) {
            case .verified:
                return .verified
            case .mismatch:
                return .mismatch
            case .notInCatalog:
                break
            }
        }
        let revealed = try? await appState.performAdmin { client, config in
            try await client.revealEnvVar(config: config, key: envKey)
        }
        guard let revealed else { return .unconfirmed }
        return EnvWriteReadback.revealMatches(value: value, revealed: revealed)
            ? .verified : .mismatch
    }
}

// MARK: - 底栏「安全凭证存储库」

private struct VaultCredentialSheet: View {
    let request: MessageVaultRequest
    @Binding var fieldValues: [String: String]
    @Binding var revealedFields: Set<String>
    @Binding var saveToVault: Bool
    let isBoxRequest: Bool
    let reuseBoxKey: (() -> Void)?
    let isSubmitting: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onEnter: () -> Void

    /// 主钮字色（C2 对比度线，2026-12-06）：白字压
    /// 深色强调 accentDark 全款仅 2.46:1（默认蓝
    /// #6BA6FF）——浅档白字（压 accentLight 全款
    /// ≥6.39:1）、深档固定深墨 #111111（压 accentDark
    /// 全款 ≥7.66:1，七款主题逐款实算）；不用
    /// DesignTokens.onAccent（深档白字与强调底同病）。
    /// 禁用态（inkMuted 底＋白字）属禁用控件，豁免。
    private static var vaultPrimaryButtonText: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x11 / 255.0, alpha: 1)
                : UIColor(DesignTokens.highlightWhite)
        })
    }

    /// 卡高下限（占屏一半，与宿主 medium 档同口径）：宿主按
    /// 内容收身定高，Box 形态藏了保存行、只剩单个钥匙字段
    /// 时整卡矮成一小条；定下限后两种形态同高开局，内容更
    /// 高时自然长高（宿主 86% 封顶内滚动），大字体不截断。
    private var sheetMinHeight: CGFloat {
        UIScreen.main.bounds.height * 0.5
    }

    private var urlText: String {
        VaultRequestCardView.displayURL(for: request)
    }

    private var canEnter: Bool {
        request.fields.allSatisfy { field in
            !(fieldValues[field]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .font(DesignTokens.largeTitleBase.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                        Text("安全凭证存储库")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(isBoxRequest ? "连接 Simular Box" : "请输入密码")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(.top, 8)

                    VStack(spacing: 10) {
                        if !urlText.isEmpty {
                            readOnlyField(urlText)
                        }

                        ForEach(request.fields, id: \.self) { field in
                            editableField(field)
                        }
                    }

                    if let reuseBoxKey {
                        Button("使用此实例已保存的云电脑密钥", action: reuseBoxKey)
                            .disabled(isSubmitting)
                    }
                    if !isBoxRequest {
                        Button {
                            saveToVault.toggle()
                            Haptics.selection()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: saveToVault
                                      ? "checkmark.square.fill" : "square")
                                    .font(DesignTokens.cardTitle.weight(.medium))
                                    .foregroundStyle(
                                        saveToVault ? DesignTokens.accent : DesignTokens.tertiaryText
                                    )
                                Text("保存到安全凭证存储库")
                                    .font(.subheadline)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    // 填充结构：内容不足下限时由这段空白把操作
                    // 区推到底部，卡高不随字段多少伸缩
                    Spacer(minLength: 0)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        Haptics.selection()
                        onEnter()
                    } label: {
                        HStack(spacing: 8) {
                            if isSubmitting {
                                ProgressView()
                                    .tint(DesignTokens.onAccent)
                                    .controlSize(.small)
                            }
                            Text(isSubmitting ? "提交中…" : (isBoxRequest ? "保存并验证" : "Enter"))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Self.vaultPrimaryButtonText)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            (canEnter && !isSubmitting)
                                ? DesignTokens.accent : DesignTokens.tertiaryText,
                            in: RoundedRectangle(
                                cornerRadius: 14, style: .continuous
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canEnter || isSubmitting)

                    Button("取消", action: onCancel)
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .disabled(isSubmitting)
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .frame(minHeight: sheetMinHeight)
            }
            .background(DesignTokens.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
        .interactiveDismissDisabled(isSubmitting)
    }

    private func readOnlyField(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(DesignTokens.primaryText)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(
                DesignTokens.pageBackground,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }

    private func editableField(_ field: String) -> some View {
        let isSecret = VaultRequestCardView.isSecretField(field)
        let isRevealed = revealedFields.contains(field)
        return HStack(spacing: 8) {
            Group {
                if isSecret && !isRevealed {
                    SecureField(
                        VaultRequestCardView.placeholder(for: field),
                        text: binding(for: field)
                    )
                } else {
                    TextField(
                        VaultRequestCardView.placeholder(for: field),
                        text: binding(for: field)
                    )
                }
            }
            .font(.subheadline)
            .foregroundStyle(DesignTokens.primaryText)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .textContentType(isSecret ? .password : .username)

            if isSecret {
                Button {
                    if isRevealed {
                        revealedFields.remove(field)
                    } else {
                        revealedFields.insert(field)
                    }
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .accessibilityLabel(L10n.string("显示或隐藏"))
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func binding(for field: String) -> Binding<String> {
        Binding(
            get: { fieldValues[field] ?? "" },
            set: { fieldValues[field] = $0 }
        )
    }
}
