import Foundation
import OneDayCore

// MARK: - Hermes v0.23.0 全原生能力扩展模型（除语音外 P0 + P1 全覆盖）

// MARK: 1. Provider OAuth & Nous Portal & Key Validation

struct OAuthProviderItem: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let name: String
    let connected: Bool
    let account: String?
    let flowType: String?
    let cliCommand: String?
    let disconnectable: Bool

    var displayName: String {
        switch id {
        case "xai-oauth": "Grok"
        case "openai-codex": "ChatGPT"
        case "nous": "Nous"
        case "qwen-oauth": "Qwen"
        case "minimax-oauth": "MiniMax"
        case "anthropic": "Anthropic"
        case "claude-code": "Claude Code"
        default: name
        }
    }

    private enum Keys: String, CodingKey {
        case id, provider, name, label, status, connected, authenticated, active, account, email, user
        case flow, flowType = "flow_type", mode, cliCommand = "cli_command", disconnectable
        case loggedIn = "logged_in", accountEmail = "account_email"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? c.decode(String.self, forKey: .provider)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? c.decodeIfPresent(String.self, forKey: .label) ?? id
        let status = try? c.nestedContainer(keyedBy: Keys.self, forKey: .status)
        let legacy = try c.decodeIfPresent(Bool.self, forKey: .connected)
            ?? c.decodeIfPresent(Bool.self, forKey: .authenticated) ?? c.decodeIfPresent(Bool.self, forKey: .active)
        connected = try status?.decodeIfPresent(Bool.self, forKey: .loggedIn) ?? legacy ?? false
        let identity = try c.decodeIfPresent(String.self, forKey: .account)
            ?? c.decodeIfPresent(String.self, forKey: .email) ?? c.decodeIfPresent(String.self, forKey: .user)
        account = try status?.decodeIfPresent(String.self, forKey: .accountEmail)
            ?? status?.decodeIfPresent(String.self, forKey: .email) ?? identity
        flowType = try c.decodeIfPresent(String.self, forKey: .flow)
            ?? c.decodeIfPresent(String.self, forKey: .flowType) ?? c.decodeIfPresent(String.self, forKey: .mode)
        cliCommand = try c.decodeIfPresent(String.self, forKey: .cliCommand)
        disconnectable = try c.decodeIfPresent(Bool.self, forKey: .disconnectable) ?? true
    }
}

struct OAuthProvidersListResponse: Decodable, Sendable {
    let providers: [OAuthProviderItem]

    enum CodingKeys: String, CodingKey {
        case providers, items, data
    }

    init(from decoder: Decoder) throws {
        if let arr = try? [OAuthProviderItem](from: decoder) {
            self.providers = arr
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.providers = (try? c.decode([OAuthProviderItem].self, forKey: .providers))
            ?? (try? c.decode([OAuthProviderItem].self, forKey: .items))
            ?? (try? c.decode([OAuthProviderItem].self, forKey: .data))
            ?? []
    }
}

struct OAuthSessionResponse: Decodable, Sendable {
    let sessionID: String?
    let authURL: String?
    let verificationURI: String?
    let pollInterval: Int
    let expiresIn: Int
    let userCode: String?
    let status: String
    let connected: Bool
    let message: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case id
        case authURL = "auth_url"
        case url
        case verificationURI = "verification_uri", verificationURL = "verification_url"
        case expiresIn = "expires_in", pollInterval = "poll_interval", errorMessage = "error_message"
        case userCode = "user_code"
        case status, state, connected, ok, message, error, detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionID = (try? c.decode(String.self, forKey: .sessionID))
            ?? (try? c.decode(String.self, forKey: .id))
        self.authURL = (try? c.decode(String.self, forKey: .authURL))
            ?? (try? c.decode(String.self, forKey: .url))
        self.verificationURI = (try? c.decode(String.self, forKey: .verificationURL))
            ?? (try? c.decode(String.self, forKey: .verificationURI))
        pollInterval = max(1, (try? c.decode(Int.self, forKey: .pollInterval)) ?? 3)
        expiresIn = max(1, (try? c.decode(Int.self, forKey: .expiresIn)) ?? 900)
        self.userCode = try? c.decode(String.self, forKey: .userCode)
        let rawStatus = (try? c.decode(String.self, forKey: .status))
            ?? (try? c.decode(String.self, forKey: .state))
            ?? "pending"
        self.status = rawStatus
        self.connected = (try? c.decode(Bool.self, forKey: .connected))
            ?? ["approved", "completed", "connected", "ok"].contains(rawStatus)
        self.message = try? c.decode(String.self, forKey: .message)
        self.error = (try? c.decode(String.self, forKey: .errorMessage))
            ?? (try? c.decode(String.self, forKey: .error))
            ?? (try? c.decode(String.self, forKey: .detail))
    }
}

struct NousPortalStatus: Decodable, Sendable {
    let loggedIn: Bool
    let provider: String?
    let email: String?
    let plan: String?
    let inferenceActive: Bool
    let toolRoutes: [String: String]
    let rawSummary: String?

    enum CodingKeys: String, CodingKey {
        case loggedIn = "logged_in"
        case authenticated, connected, provider
        case activeProvider = "active_provider"
        case email, user, plan, tier, accountTier = "account_tier"
        case inferenceActive = "inference_active"
        case toolRoutes = "tool_routes"
        case routes, summary, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.loggedIn = (try? c.decode(Bool.self, forKey: .loggedIn))
            ?? (try? c.decode(Bool.self, forKey: .authenticated))
            ?? (try? c.decode(Bool.self, forKey: .connected))
            ?? false
        self.provider = (try? c.decode(String.self, forKey: .activeProvider))
            ?? (try? c.decode(String.self, forKey: .provider))
        self.email = (try? c.decode(String.self, forKey: .email))
            ?? (try? c.decode(String.self, forKey: .user))
        self.plan = (try? c.decode(String.self, forKey: .accountTier))
            ?? (try? c.decode(String.self, forKey: .plan))
            ?? (try? c.decode(String.self, forKey: .tier))
        self.inferenceActive = (try? c.decode(Bool.self, forKey: .inferenceActive)) ?? self.loggedIn
        self.toolRoutes = (try? c.decode([String: String].self, forKey: .toolRoutes))
            ?? (try? c.decode([String: String].self, forKey: .routes))
            ?? [:]
        self.rawSummary = (try? c.decode(String.self, forKey: .summary))
            ?? (try? c.decode(String.self, forKey: .message))
    }
}

struct ProviderValidateResult: Decodable, Sendable {
    let valid: Bool
    let message: String
    let modelCount: Int?

    enum CodingKeys: String, CodingKey {
        case valid, ok, message, error, detail, models
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ok = (try? c.decode(Bool.self, forKey: .valid))
            ?? (try? c.decode(Bool.self, forKey: .ok))
            ?? false
        self.valid = ok
        let msg = (try? c.decode(String.self, forKey: .message))
            ?? (try? c.decode(String.self, forKey: .error))
            ?? (try? c.decode(String.self, forKey: .detail))
        self.message = msg ?? (ok ? "验证通过，接口连通正常" : "验证未通过，请检查密钥与地址")
        if let arr = try? c.decode([String].self, forKey: .models) {
            self.modelCount = arr.count
        } else {
            self.modelCount = nil
        }
    }
}

// MARK: 2. Toolsets Post-Setup & Computer Use

struct ToolsetPostSetupReceipt: Decodable, Sendable {
    let ok: Bool
    let message: String

    enum CodingKeys: String, CodingKey { case ok, message, output, detail }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = (try? c.decode(Bool.self, forKey: .ok)) ?? true
        self.message = (try? c.decode(String.self, forKey: .message))
            ?? (try? c.decode(String.self, forKey: .output))
            ?? (try? c.decode(String.self, forKey: .detail))
            ?? "已完成工具初始化"
    }
}

// MARK: 3. Messaging Onboarding (Telegram / WhatsApp) & Relay

struct MessagingOnboardingState: Decodable, Sendable {
    let pairingID: String
    let status: String
    let qrDataURL: String?
    let qrText: String?
    let botUsername: String?
    let phoneNumber: String?
    let message: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case pairingID = "pairing_id"
        case id, status, state
        case qrDataURL = "qr_data_url"
        case qr = "qr"
        case qrText = "qr_text"
        case botUsername = "bot_username"
        case phoneNumber = "phone_number"
        case message, error, detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pairingID = (try? c.decode(String.self, forKey: .pairingID))
            ?? (try? c.decode(String.self, forKey: .id))
            ?? ""
        self.status = (try? c.decode(String.self, forKey: .status))
            ?? (try? c.decode(String.self, forKey: .state))
            ?? "pending"
        self.qrDataURL = (try? c.decode(String.self, forKey: .qrDataURL))
            ?? (try? c.decode(String.self, forKey: .qr))
        self.qrText = try? c.decode(String.self, forKey: .qrText)
        self.botUsername = try? c.decode(String.self, forKey: .botUsername)
        self.phoneNumber = try? c.decode(String.self, forKey: .phoneNumber)
        self.message = try? c.decode(String.self, forKey: .message)
        self.error = (try? c.decode(String.self, forKey: .error))
            ?? (try? c.decode(String.self, forKey: .detail))
    }
}

struct MessagingRelayAccount: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let platform: String
    let platformUserID: String
    let displayName: String?
    let linkedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, platform
        case platformUserID = "platform_user_id"
        case userID = "user_id"
        case displayName = "display_name"
        case username, name
        case linkedAt = "linked_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let plat = (try? c.decode(String.self, forKey: .platform)) ?? "unknown"
        let uid = (try? c.decode(String.self, forKey: .platformUserID))
            ?? (try? c.decode(String.self, forKey: .userID))
            ?? UUID().uuidString
        self.platform = plat
        self.platformUserID = uid
        self.id = (try? c.decode(String.self, forKey: .id)) ?? "\(plat):\(uid)"
        self.displayName = (try? c.decode(String.self, forKey: .displayName))
            ?? (try? c.decode(String.self, forKey: .username))
            ?? (try? c.decode(String.self, forKey: .name))
        self.linkedAt = try? c.decode(String.self, forKey: .linkedAt)
    }
}

struct MessagingRelayResponse: Decodable, Sendable {
    let enabled: Bool
    let accounts: [MessagingRelayAccount]

    enum CodingKeys: String, CodingKey { case enabled, accounts, links }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        self.accounts = (try? c.decode([MessagingRelayAccount].self, forKey: .accounts))
            ?? (try? c.decode([MessagingRelayAccount].self, forKey: .links))
            ?? []
    }
}

struct MessagingRelayLinkReceipt: Decodable, Sendable {
    let code: String
    let url: String?
    let status: String
    let instructions: String?

    enum CodingKeys: String, CodingKey { case code, link_code, url, status, instructions, message }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.code = (try? c.decode(String.self, forKey: .code))
            ?? (try? c.decode(String.self, forKey: .link_code))
            ?? ""
        self.url = try? c.decode(String.self, forKey: .url)
        self.status = (try? c.decode(String.self, forKey: .status)) ?? "pending"
        self.instructions = (try? c.decode(String.self, forKey: .instructions))
            ?? (try? c.decode(String.self, forKey: .message))
    }
}

// MARK: 4. Ops Diagnostics, Prompt Size, Debug Share, Config Migrate & Restore

struct OpsDiagnosticResult: Decodable, Sendable {
    let ok: Bool
    let pid: Int?
    let name: String?
    let output: String?
    let shareURL: String?
    let path: String?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case ok, pid, name, output, text, report, url
        case shareURL = "share_url"
        case path, archive, message, detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = (try? c.decode(Bool.self, forKey: .ok)) ?? true
        self.pid = try? c.decode(Int.self, forKey: .pid)
        self.name = try? c.decode(String.self, forKey: .name)
        self.output = (try? c.decode(String.self, forKey: .output))
            ?? (try? c.decode(String.self, forKey: .text))
            ?? (try? c.decode(String.self, forKey: .report))
        self.shareURL = (try? c.decode(String.self, forKey: .shareURL))
            ?? (try? c.decode(String.self, forKey: .url))
        self.path = (try? c.decode(String.self, forKey: .path))
            ?? (try? c.decode(String.self, forKey: .archive))
        self.message = (try? c.decode(String.self, forKey: .message))
            ?? (try? c.decode(String.self, forKey: .detail))
    }
}

// MARK: 5. Local Models Search, Jobs, Quickstart, Runtime Install & Sideload

struct LocalModelSearchHit: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let repo: String
    let downloads: Int?
    let likes: Int?
    let tags: [String]
    let summary: String?

    enum CodingKeys: String, CodingKey {
        case id, repo, repo_id, name, downloads, likes, tags, description, summary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let r = (try? c.decode(String.self, forKey: .repo))
            ?? (try? c.decode(String.self, forKey: .repo_id))
            ?? (try? c.decode(String.self, forKey: .id))
            ?? (try? c.decode(String.self, forKey: .name))
            ?? ""
        self.repo = r
        self.id = r.isEmpty ? UUID().uuidString : r
        self.downloads = try? c.decode(Int.self, forKey: .downloads)
        self.likes = try? c.decode(Int.self, forKey: .likes)
        self.tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        self.summary = (try? c.decode(String.self, forKey: .summary))
            ?? (try? c.decode(String.self, forKey: .description))
    }
}

struct LocalModelSearchResponse: Decodable, Sendable {
    let results: [LocalModelSearchHit]

    enum CodingKeys: String, CodingKey { case results, models, items }

    init(from decoder: Decoder) throws {
        if let arr = try? [LocalModelSearchHit](from: decoder) {
            self.results = arr
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.results = (try? c.decode([LocalModelSearchHit].self, forKey: .results))
            ?? (try? c.decode([LocalModelSearchHit].self, forKey: .models))
            ?? (try? c.decode([LocalModelSearchHit].self, forKey: .items))
            ?? []
    }
}

struct LocalModelRepoFile: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let filename: String
    let sizeBytes: Int64?
    let quantization: String?

    enum CodingKeys: String, CodingKey {
        case filename, name, path, size, size_bytes, quantization, quant
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let f = (try? c.decode(String.self, forKey: .filename))
            ?? (try? c.decode(String.self, forKey: .name))
            ?? (try? c.decode(String.self, forKey: .path))
            ?? ""
        self.filename = f
        self.id = f.isEmpty ? UUID().uuidString : f
        self.sizeBytes = (try? c.decode(Int64.self, forKey: .size_bytes))
            ?? (try? c.decode(Int64.self, forKey: .size))
        self.quantization = (try? c.decode(String.self, forKey: .quantization))
            ?? (try? c.decode(String.self, forKey: .quant))
    }
}

struct LocalModelRepoFilesResponse: Decodable, Sendable {
    let files: [LocalModelRepoFile]

    enum CodingKeys: String, CodingKey { case files, items }

    init(from decoder: Decoder) throws {
        if let arr = try? [LocalModelRepoFile](from: decoder) {
            self.files = arr
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.files = (try? c.decode([LocalModelRepoFile].self, forKey: .files))
            ?? (try? c.decode([LocalModelRepoFile].self, forKey: .items))
            ?? []
    }
}

struct LocalModelJob: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let kind: String
    let status: String
    let progress: Double?
    let label: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case id, job_id, kind, type, status, state, progress, percent, label, model_id, filename, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .job_id))
            ?? (try? c.decode(String.self, forKey: .id))
            ?? UUID().uuidString
        self.kind = (try? c.decode(String.self, forKey: .kind))
            ?? (try? c.decode(String.self, forKey: .type))
            ?? "download"
        self.status = (try? c.decode(String.self, forKey: .status))
            ?? (try? c.decode(String.self, forKey: .state))
            ?? "running"
        if let p = try? c.decode(Double.self, forKey: .progress) {
            self.progress = p > 1.0 ? p / 100.0 : p
        } else if let pct = try? c.decode(Double.self, forKey: .percent) {
            self.progress = pct > 1.0 ? pct / 100.0 : pct
        } else {
            self.progress = nil
        }
        self.label = (try? c.decode(String.self, forKey: .label))
            ?? (try? c.decode(String.self, forKey: .model_id))
            ?? (try? c.decode(String.self, forKey: .filename))
        self.error = try? c.decode(String.self, forKey: .error)
    }
}

struct LocalModelJobsResponse: Decodable, Sendable {
    let jobs: [LocalModelJob]

    enum CodingKeys: String, CodingKey { case jobs, items }

    init(from decoder: Decoder) throws {
        if let arr = try? [LocalModelJob](from: decoder) {
            self.jobs = arr
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.jobs = (try? c.decode([LocalModelJob].self, forKey: .jobs))
            ?? (try? c.decode([LocalModelJob].self, forKey: .items))
            ?? []
    }
}

// MARK: 6. Workspaces & Direct FS Browser (/api/chat/workspaces, /api/fs/*)

struct ChatWorkspaceItem: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let isGitRepo: Bool
    let branch: String?

    enum CodingKeys: String, CodingKey {
        case id, name, label, path, cwd, isGitRepo = "is_git_repo", git_root, branch
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let p = (try? c.decode(String.self, forKey: .path))
            ?? (try? c.decode(String.self, forKey: .cwd))
            ?? ""
        self.path = p
        self.id = (try? c.decode(String.self, forKey: .id)) ?? (p.isEmpty ? UUID().uuidString : p)
        self.name = (try? c.decode(String.self, forKey: .name))
            ?? (try? c.decode(String.self, forKey: .label))
            ?? (p as NSString).lastPathComponent
        let gitRoot = try? c.decode(String.self, forKey: .git_root)
        self.isGitRepo = (try? c.decode(Bool.self, forKey: .isGitRepo)) ?? (gitRoot != nil)
        self.branch = try? c.decode(String.self, forKey: .branch)
    }
}

struct ChatWorkspacesResponse: Decodable, Sendable {
    let workspaces: [ChatWorkspaceItem]

    enum CodingKeys: String, CodingKey { case workspaces, items, projects }

    init(from decoder: Decoder) throws {
        if let arr = try? [ChatWorkspaceItem](from: decoder) {
            self.workspaces = arr
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workspaces = (try? c.decode([ChatWorkspaceItem].self, forKey: .workspaces))
            ?? (try? c.decode([ChatWorkspaceItem].self, forKey: .projects))
            ?? (try? c.decode([ChatWorkspaceItem].self, forKey: .items))
            ?? []
    }
}

struct WorkspaceFSItem: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let isDirectory: Bool
    let sizeBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case name, path, is_dir, isDirectory, type, kind, size, size_bytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let p = (try? c.decode(String.self, forKey: .path)) ?? ""
        let n = (try? c.decode(String.self, forKey: .name)) ?? (p as NSString).lastPathComponent
        self.path = p
        self.name = n
        self.id = p.isEmpty ? n : p
        let rawType = (try? c.decode(String.self, forKey: .type))
            ?? (try? c.decode(String.self, forKey: .kind))
        self.isDirectory = (try? c.decode(Bool.self, forKey: .is_dir))
            ?? (try? c.decode(Bool.self, forKey: .isDirectory))
            ?? (rawType == "dir" || rawType == "directory")
        self.sizeBytes = (try? c.decode(Int64.self, forKey: .size_bytes))
            ?? (try? c.decode(Int64.self, forKey: .size))
    }
}

struct WorkspaceFSListResponse: Decodable, Sendable {
    let path: String
    let entries: [WorkspaceFSItem]

    enum CodingKeys: String, CodingKey { case path, cwd, entries, items, files }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = (try? c.decode(String.self, forKey: .path))
            ?? (try? c.decode(String.self, forKey: .cwd))
            ?? ""
        self.entries = (try? c.decode([WorkspaceFSItem].self, forKey: .entries))
            ?? (try? c.decode([WorkspaceFSItem].self, forKey: .items))
            ?? (try? c.decode([WorkspaceFSItem].self, forKey: .files))
            ?? []
    }
}

struct WorkspaceFSTextResponse: Decodable, Sendable {
    let path: String
    let content: String
    let truncated: Bool

    enum CodingKeys: String, CodingKey { case path, content, text, truncated }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = (try? c.decode(String.self, forKey: .path)) ?? ""
        self.content = (try? c.decode(String.self, forKey: .content))
            ?? (try? c.decode(String.self, forKey: .text))
            ?? ""
        self.truncated = (try? c.decode(Bool.self, forKey: .truncated)) ?? false
    }
}

// MARK: 7. Gateway Migrate & Git Extras

struct GatewayMigratePlan: Decodable, Sendable {
    let needed: Bool
    let summary: String
    let steps: [String]

    enum CodingKeys: String, CodingKey { case needed, has_changes, summary, message, steps, actions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stepsArr = (try? c.decode([String].self, forKey: .steps))
            ?? (try? c.decode([String].self, forKey: .actions))
            ?? []
        self.steps = stepsArr
        self.needed = (try? c.decode(Bool.self, forKey: .needed))
            ?? (try? c.decode(Bool.self, forKey: .has_changes))
            ?? !stepsArr.isEmpty
        self.summary = (try? c.decode(String.self, forKey: .summary))
            ?? (try? c.decode(String.self, forKey: .message))
            ?? (stepsArr.isEmpty ? "当前网关配置已是最新，无需迁移" : "检测到 \(stepsArr.count) 项待迁移配置")
    }
}

struct GitGHAuthStatus: Decodable, Sendable {
    let authenticated: Bool
    let username: String?
    let host: String?
    let message: String?

    enum CodingKeys: String, CodingKey { case authenticated, logged_in, ok, username, user, host, message }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.authenticated = (try? c.decode(Bool.self, forKey: .authenticated))
            ?? (try? c.decode(Bool.self, forKey: .logged_in))
            ?? (try? c.decode(Bool.self, forKey: .ok))
            ?? false
        self.username = (try? c.decode(String.self, forKey: .username))
            ?? (try? c.decode(String.self, forKey: .user))
        self.host = try? c.decode(String.self, forKey: .host)
        self.message = try? c.decode(String.self, forKey: .message)
    }
}

// MARK: - HermesClient 全原生扩展方法

extension HermesClient {

    private func nativeEncodedSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    // MARK: 1. Provider OAuth & Nous Portal & Key Validation

    func oauthProviders(config: ServerConfig) async throws -> [OAuthProviderItem] {
        let resp: OAuthProvidersListResponse = try await getJSON(
            config: config, path: "/api/providers/oauth",
            endpoint: L10n.string("OAuth 服务商列表")
        )
        return resp.providers
    }

    func startOAuthLogin(config: ServerConfig, providerID: String) async throws -> OAuthSessionResponse {
        try await sendJSONDecoding(
            config: config,
            path: "/api/providers/oauth/\(nativeEncodedSegment(providerID))/start",
            method: "POST",
            endpoint: L10n.string("发起 OAuth 登录"),
            body: [:]
        )
    }

    func pollOAuthSession(
        config: ServerConfig, providerID: String, sessionID: String
    ) async throws -> OAuthSessionResponse {
        try await getJSON(
            config: config,
            path: "/api/providers/oauth/\(nativeEncodedSegment(providerID))/poll/\(nativeEncodedSegment(sessionID))",
            endpoint: L10n.string("定时检查 OAuth 状态")
        )
    }

    func submitOAuthCode(
        config: ServerConfig, providerID: String, sessionID: String?, code: String
    ) async throws -> OAuthSessionResponse {
        var body: [String: JSONValue] = ["code": .string(code)]
        if let sessionID, !sessionID.isEmpty {
            body["session_id"] = .string(sessionID)
        }
        return try await sendJSONDecoding(
            config: config,
            path: "/api/providers/oauth/\(nativeEncodedSegment(providerID))/submit",
            method: "POST",
            endpoint: L10n.string("提交 OAuth 授权码"),
            body: body
        )
    }

    func disconnectOAuthProvider(config: ServerConfig, providerID: String) async throws {
        try await sendJSON(
            config: config,
            path: "/api/providers/oauth/\(nativeEncodedSegment(providerID))",
            method: "DELETE",
            endpoint: L10n.string("断开 OAuth 授权")
        )
    }

    func cancelOAuthSession(config: ServerConfig, sessionID: String) async throws {
        try await sendJSON(
            config: config,
            path: "/api/providers/oauth/sessions/\(nativeEncodedSegment(sessionID))",
            method: "DELETE",
            endpoint: L10n.string("取消 OAuth 会话")
        )
    }

    func nousPortalStatus(config: ServerConfig) async throws -> NousPortalStatus {
        try await getJSON(
            config: config, path: "/api/portal",
            endpoint: L10n.string("Nous Portal 状态")
        )
    }

    func validateProviderKey(
        config: ServerConfig, provider: String, apiKey: String, baseURL: String? = nil
    ) async throws -> ProviderValidateResult {
        var body: [String: JSONValue] = [
            "provider": .string(provider),
            "api_key": .string(apiKey),
        ]
        if let baseURL, !baseURL.isEmpty {
            body["base_url"] = .string(baseURL)
        }
        return try await sendJSONDecoding(
            config: config, path: "/api/providers/validate",
            method: "POST", endpoint: L10n.string("校验服务商密钥"),
            body: body
        )
    }

    // MARK: 2. Toolsets Env & Post-Setup & Computer-Use Permissions

    func saveToolsetEnv(
        config: ServerConfig, name: String, env: [String: String]
    ) async throws {
        try await sendJSON(
            config: config,
            path: "/api/tools/toolsets/\(nativeEncodedSegment(name))/env",
            method: "PUT",
            endpoint: L10n.string("保存工具集密钥"),
            body: ["env": .object(env.mapValues { .string($0) })]
        )
    }

    func runToolsetPostSetup(
        config: ServerConfig, name: String
    ) async throws -> ToolsetPostSetupReceipt {
        try await sendJSONDecoding(
            config: config,
            path: "/api/tools/toolsets/\(nativeEncodedSegment(name))/post-setup",
            method: "POST",
            endpoint: L10n.string("工具集初始化"),
            body: [:]
        )
    }

    func grantComputerUsePermissions(config: ServerConfig) async throws -> ToolsetPostSetupReceipt {
        try await sendJSONDecoding(
            config: config,
            path: "/api/tools/computer-use/permissions/grant",
            method: "POST",
            endpoint: L10n.string("授予电脑操作权限"),
            body: [:]
        )
    }

    // MARK: 3. Messaging Onboarding (Telegram / WhatsApp) & Relay

    func startMessagingOnboarding(
        config: ServerConfig, platform: String, botToken: String? = nil
    ) async throws -> MessagingOnboardingState {
        var body: [String: JSONValue] = [:]
        if let botToken, !botToken.isEmpty {
            body["bot_token"] = .string(botToken)
        }
        return try await sendJSONDecoding(
            config: config,
            path: "/api/messaging/\(nativeEncodedSegment(platform))/onboarding/start",
            method: "POST",
            endpoint: L10n.string("启动频道配对向导"),
            body: body
        )
    }

    func pollMessagingOnboarding(
        config: ServerConfig, platform: String, pairingID: String
    ) async throws -> MessagingOnboardingState {
        try await getJSON(
            config: config,
            path: "/api/messaging/\(nativeEncodedSegment(platform))/onboarding/\(nativeEncodedSegment(pairingID))",
            endpoint: L10n.string("查询频道配对状态")
        )
    }

    func applyMessagingOnboarding(
        config: ServerConfig, platform: String, pairingID: String
    ) async throws -> MessagingOnboardingState {
        try await sendJSONDecoding(
            config: config,
            path: "/api/messaging/\(nativeEncodedSegment(platform))/onboarding/\(nativeEncodedSegment(pairingID))/apply",
            method: "POST",
            endpoint: L10n.string("应用频道配对"),
            body: [:]
        )
    }

    func cancelMessagingOnboarding(
        config: ServerConfig, platform: String, pairingID: String
    ) async throws {
        try await sendJSON(
            config: config,
            path: "/api/messaging/\(nativeEncodedSegment(platform))/onboarding/\(nativeEncodedSegment(pairingID))",
            method: "DELETE",
            endpoint: L10n.string("取消频道配对")
        )
    }

    func messagingRelay(config: ServerConfig) async throws -> MessagingRelayResponse {
        try await getJSON(
            config: config, path: "/api/messaging/relay",
            endpoint: L10n.string("消息中继列表")
        )
    }

    func requestMessagingRelayLink(
        config: ServerConfig, platform: String
    ) async throws -> MessagingRelayLinkReceipt {
        try await sendJSONDecoding(
            config: config,
            path: "/api/messaging/relay/\(nativeEncodedSegment(platform))/link",
            method: "POST",
            endpoint: L10n.string("生成中继绑定码"),
            body: [:]
        )
    }

    func pollMessagingRelayLink(
        config: ServerConfig, code: String
    ) async throws -> MessagingRelayLinkReceipt {
        try await getJSON(
            config: config,
            path: "/api/messaging/relay/link/\(nativeEncodedSegment(code))",
            endpoint: L10n.string("查询中继绑定状态")
        )
    }

    func unlinkMessagingRelayAccount(
        config: ServerConfig, platform: String, platformUserID: String
    ) async throws {
        try await sendJSON(
            config: config,
            path: "/api/messaging/relay/\(nativeEncodedSegment(platform))/accounts/\(nativeEncodedSegment(platformUserID))",
            method: "DELETE",
            endpoint: L10n.string("解绑中继账号")
        )
    }

    // MARK: 4. Ops Diagnostics, Prompt Size, Debug Share, Migrate & Backup Restore

    func opsPromptSize(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/ops/prompt-size",
            method: "POST", endpoint: L10n.string("系统提示词体积分析"),
            body: [:]
        )
    }

    func opsDump(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/ops/dump",
            method: "POST", endpoint: L10n.string("生成排障导出包"),
            body: [:]
        )
    }

    func opsDebugShare(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/ops/debug-share",
            method: "POST", endpoint: L10n.string("生成排障分享包"),
            body: [:]
        )
    }

    func opsConfigMigrate(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/ops/config-migrate",
            method: "POST", endpoint: L10n.string("配置自动迁移"),
            body: [:]
        )
    }

    func opsImportArchive(
        config: ServerConfig, archivePath: String
    ) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/ops/import",
            method: "POST", endpoint: L10n.string("从存档导入恢复"),
            body: ["archive": .string(archivePath)]
        )
    }

    func opsImportUpload(
        config: ServerConfig, fileName: String, data: Data
    ) async throws -> OpsDiagnosticResult {
        let boundary = "HodieBackup-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: config.endpoint("/api/ops/import-upload"))
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (respData, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.fromHTTPResponse(
                endpoint: L10n.string("上传备份并恢复"),
                status: http.statusCode,
                data: respData,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        if let parsed = try? decoder.decode(OpsDiagnosticResult.self, from: respData) {
            return parsed
        }
        return OpsDiagnosticResult(from: AnyDecodableOK(ok: true))
    }

    // MARK: 5. Local Models Full Suite

    func searchLocalModels(
        config: ServerConfig, query: String, limit: Int = 20
    ) async throws -> [LocalModelSearchHit] {
        let resp: LocalModelSearchResponse = try await getJSON(
            config: config, path: "/api/local-models/search",
            endpoint: L10n.string("搜索本地模型"),
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
        return resp.results
    }

    func localModelRepoFiles(
        config: ServerConfig, repo: String
    ) async throws -> [LocalModelRepoFile] {
        let resp: LocalModelRepoFilesResponse = try await getJSON(
            config: config, path: "/api/local-models/search/files",
            endpoint: L10n.string("模型仓库文件"),
            query: [URLQueryItem(name: "repo", value: repo)]
        )
        return resp.files
    }

    func downloadBrowsedLocalModel(
        config: ServerConfig, repo: String, filename: String
    ) async throws {
        try await sendJSON(
            config: config, path: "/api/local-models/download-browsed",
            method: "POST", endpoint: L10n.string("下载选中模型文件"),
            body: ["repo": .string(repo), "filename": .string(filename)]
        )
    }

    func localModelJobs(config: ServerConfig) async throws -> [LocalModelJob] {
        let resp: LocalModelJobsResponse = try await getJSON(
            config: config, path: "/api/local-models/jobs",
            endpoint: L10n.string("本地模型任务列表")
        )
        return resp.jobs
    }

    func pauseLocalModelDownload(config: ServerConfig, jobID: String) async throws {
        try await sendJSON(
            config: config, path: "/api/local-models/download/pause",
            method: "POST", endpoint: L10n.string("暂停下载"),
            body: ["job_id": .string(jobID)]
        )
    }

    func resumeLocalModelDownload(config: ServerConfig, jobID: String) async throws {
        try await sendJSON(
            config: config, path: "/api/local-models/download/resume",
            method: "POST", endpoint: L10n.string("继续下载"),
            body: ["job_id": .string(jobID)]
        )
    }

    func quickstartLocalModels(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/local-models/quickstart",
            method: "POST", endpoint: L10n.string("本地模型一键启航"),
            body: [:]
        )
    }

    func installLocalModelRuntime(
        config: ServerConfig, runtime: String = "llama-server"
    ) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/local-models/runtime/install",
            method: "POST", endpoint: L10n.string("安装本地推理引擎"),
            body: ["runtime": .string(runtime)]
        )
    }

    func sideloadLocalModel(
        config: ServerConfig, path: String, name: String? = nil
    ) async throws {
        var body: [String: JSONValue] = ["path": .string(path)]
        if let name, !name.isEmpty { body["name"] = .string(name) }
        try await sendJSON(
            config: config, path: "/api/local-models/sideload",
            method: "POST", endpoint: L10n.string("侧载本地模型"),
            body: body
        )
    }

    // MARK: 6. Workspaces & Direct FS Browser (/api/chat/workspaces, /api/fs/*)

    func chatWorkspaces(
        config: ServerConfig, scan: Bool = false
    ) async throws -> [ChatWorkspaceItem] {
        let resp: ChatWorkspacesResponse = try await getJSON(
            config: config, path: "/api/chat/workspaces",
            endpoint: L10n.string("工作区列表"),
            query: [URLQueryItem(name: "scan", value: scan ? "true" : "false")]
        )
        return resp.workspaces
    }

    func fsDefaultCwd(config: ServerConfig) async throws -> String {
        let raw: JSONValue = try await getJSON(
            config: config, path: "/api/fs/default-cwd",
            endpoint: L10n.string("默认工作目录")
        )
        return raw.objectValue?["path"]?.stringValue
            ?? raw.objectValue?["cwd"]?.stringValue
            ?? raw.stringValue
            ?? "/"
    }

    func fsList(config: ServerConfig, path: String) async throws -> WorkspaceFSListResponse {
        try await getJSON(
            config: config, path: "/api/fs/list",
            endpoint: L10n.string("工作区目录列表"),
            query: [URLQueryItem(name: "path", value: path)]
        )
    }

    func fsReadText(config: ServerConfig, path: String) async throws -> WorkspaceFSTextResponse {
        try await getJSON(
            config: config, path: "/api/fs/read-text",
            endpoint: L10n.string("读取工作区文件"),
            query: [URLQueryItem(name: "path", value: path)]
        )
    }

    func fsWriteText(config: ServerConfig, path: String, content: String) async throws {
        try await sendJSON(
            config: config, path: "/api/fs/write-text",
            method: "POST", endpoint: L10n.string("保存工作区文件"),
            body: ["path": .string(path), "content": .string(content)]
        )
    }

    func fsGitRoot(config: ServerConfig, path: String) async throws -> String? {
        let raw: JSONValue = try await getJSON(
            config: config, path: "/api/fs/git-root",
            endpoint: L10n.string("Git 根目录"),
            query: [URLQueryItem(name: "path", value: path)]
        )
        return raw.objectValue?["git_root"]?.stringValue
            ?? raw.objectValue?["root"]?.stringValue
            ?? raw.objectValue?["path"]?.stringValue
    }

    // MARK: 7. Gateway Drain / Migrate & Git Extras

    func gatewayDrain(config: ServerConfig, cancel: Bool) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/gateway/drain",
            method: "POST", endpoint: L10n.string("网关优雅排空"),
            body: ["action": .string(cancel ? "cancel" : "drain")]
        )
    }

    func gatewayMigratePlan(config: ServerConfig) async throws -> GatewayMigratePlan {
        try await getJSON(
            config: config, path: "/api/gateway/migrate/plan",
            endpoint: L10n.string("网关迁移计划")
        )
    }

    func gatewayMigrate(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await sendJSONDecoding(
            config: config, path: "/api/gateway/migrate",
            method: "POST", endpoint: L10n.string("执行网关迁移"),
            body: [:]
        )
    }

    func gitBaseBranches(config: ServerConfig, path: String) async throws -> [String] {
        let raw: JSONValue = try await getJSON(
            config: config, path: "/api/git/base-branches",
            endpoint: L10n.string("Git 基线分支"),
            query: [URLQueryItem(name: "path", value: path)]
        )
        if let arr = raw.objectValue?["branches"]?.arrayValue {
            return arr.compactMap(\.stringValue)
        }
        return raw.arrayValue?.compactMap(\.stringValue) ?? []
    }

    func gitFileDiff(config: ServerConfig, path: String, file: String) async throws -> String {
        let resp: GitDiffResponse = try await getJSON(
            config: config, path: "/api/git/file-diff",
            endpoint: L10n.string("Git 文件差异"),
            query: [
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "file", value: file),
            ]
        )
        return resp.diff
    }

    func gitGHAuthStatus(config: ServerConfig, refresh: Bool = false) async throws -> GitGHAuthStatus {
        try await getJSON(
            config: config, path: "/api/git/gh-auth",
            endpoint: L10n.string("GitHub CLI 登录状态"),
            query: [URLQueryItem(name: "refresh", value: refresh ? "true" : "false")]
        )
    }

    // MARK: 8. WebSocket 票据签发（/api/auth/ws-ticket — 供实时事件流与原生屏幕流共用）

    /// 票据 fail-fast（抄 HQ ticketTimeout 阶梯）：
    /// immediateSession 不等 connectivity、请求超时
    /// 8 秒封顶（旧口径 standardSession waitsFor-
    /// Connectivity＋45 秒资源上限，拨号链无期限）；
    /// 池化旧连接 -1005 立即重试一次。401 原样上抛
    /// 给 performAdmin 走 refresh 重试一次。
    func issueWebSocketTicket(config: ServerConfig) async throws -> String {
        var request = URLRequest(
            url: config.endpoint("/api/auth/ws-ticket"))
        request.httpMethod = "POST"
        request.timeoutInterval = GatewayReconnectLadder
            .ticketTimeoutSeconds(afterTimeouts: 0)
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let transport = OneDayNetworkTransport.shared
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await transport.performHTTP(
                request, using: transport.immediateSession)
        } catch let error as URLError
            where error.code == .networkConnectionLost {
            // -1005：池化旧连接已死，立即重试一次
            do {
                (data, http) = try await transport.performHTTP(
                    request, using: transport.immediateSession)
            } catch {
                throw mapNetworkError(error)
            }
        } catch {
            throw mapNetworkError(error)
        }
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.fromHTTPResponse(
                endpoint: L10n.string("签发实时连接票据"),
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        let raw = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let ticket = raw?.objectValue?["ticket"]?.stringValue,
              !ticket.isEmpty else {
            throw HermesError.decodingFailed(endpoint: L10n.string("签发实时连接票据"))
        }
        return ticket
    }
}

// MARK: - HermesClientProtocol 协议转发（供 appState.performAdmin 闭包内通过协议接口直接调用）

extension HermesClientProtocol {
    private var concreteClient: HermesClient {
        get throws {
            guard let c = self as? HermesClient else {
                throw HermesError.sessionExpired
            }
            return c
        }
    }

    func oauthProviders(config: ServerConfig) async throws -> [OAuthProviderItem] {
        try await concreteClient.oauthProviders(config: config)
    }

    func startOAuthLogin(config: ServerConfig, providerID: String) async throws -> OAuthSessionResponse {
        try await concreteClient.startOAuthLogin(config: config, providerID: providerID)
    }

    func pollOAuthSession(config: ServerConfig, providerID: String, sessionID: String) async throws -> OAuthSessionResponse {
        try await concreteClient.pollOAuthSession(config: config, providerID: providerID, sessionID: sessionID)
    }

    func submitOAuthCode(config: ServerConfig, providerID: String, sessionID: String?, code: String) async throws -> OAuthSessionResponse {
        try await concreteClient.submitOAuthCode(config: config, providerID: providerID, sessionID: sessionID, code: code)
    }

    func disconnectOAuthProvider(config: ServerConfig, providerID: String) async throws {
        try await concreteClient.disconnectOAuthProvider(config: config, providerID: providerID)
    }

    func cancelOAuthSession(config: ServerConfig, sessionID: String) async throws {
        try await concreteClient.cancelOAuthSession(config: config, sessionID: sessionID)
    }

    func nousPortalStatus(config: ServerConfig) async throws -> NousPortalStatus {
        try await concreteClient.nousPortalStatus(config: config)
    }

    func validateProviderKey(config: ServerConfig, provider: String, apiKey: String, baseURL: String? = nil) async throws -> ProviderValidateResult {
        try await concreteClient.validateProviderKey(config: config, provider: provider, apiKey: apiKey, baseURL: baseURL)
    }

    func saveToolsetEnv(config: ServerConfig, name: String, env: [String: String]) async throws {
        try await concreteClient.saveToolsetEnv(config: config, name: name, env: env)
    }

    func runToolsetPostSetup(config: ServerConfig, name: String) async throws -> ToolsetPostSetupReceipt {
        try await concreteClient.runToolsetPostSetup(config: config, name: name)
    }

    func grantComputerUsePermissions(config: ServerConfig) async throws -> ToolsetPostSetupReceipt {
        try await concreteClient.grantComputerUsePermissions(config: config)
    }

    func startMessagingOnboarding(config: ServerConfig, platform: String, botToken: String? = nil) async throws -> MessagingOnboardingState {
        try await concreteClient.startMessagingOnboarding(config: config, platform: platform, botToken: botToken)
    }

    func pollMessagingOnboarding(config: ServerConfig, platform: String, pairingID: String) async throws -> MessagingOnboardingState {
        try await concreteClient.pollMessagingOnboarding(config: config, platform: platform, pairingID: pairingID)
    }

    func applyMessagingOnboarding(config: ServerConfig, platform: String, pairingID: String) async throws -> MessagingOnboardingState {
        try await concreteClient.applyMessagingOnboarding(config: config, platform: platform, pairingID: pairingID)
    }

    func cancelMessagingOnboarding(config: ServerConfig, platform: String, pairingID: String) async throws {
        try await concreteClient.cancelMessagingOnboarding(config: config, platform: platform, pairingID: pairingID)
    }

    func messagingRelay(config: ServerConfig) async throws -> MessagingRelayResponse {
        try await concreteClient.messagingRelay(config: config)
    }

    func requestMessagingRelayLink(config: ServerConfig, platform: String) async throws -> MessagingRelayLinkReceipt {
        try await concreteClient.requestMessagingRelayLink(config: config, platform: platform)
    }

    func pollMessagingRelayLink(config: ServerConfig, code: String) async throws -> MessagingRelayLinkReceipt {
        try await concreteClient.pollMessagingRelayLink(config: config, code: code)
    }

    func unlinkMessagingRelayAccount(config: ServerConfig, platform: String, platformUserID: String) async throws {
        try await concreteClient.unlinkMessagingRelayAccount(config: config, platform: platform, platformUserID: platformUserID)
    }

    func opsPromptSize(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await concreteClient.opsPromptSize(config: config)
    }

    func opsDump(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await concreteClient.opsDump(config: config)
    }

    func opsDebugShare(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await concreteClient.opsDebugShare(config: config)
    }

    func opsConfigMigrate(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await concreteClient.opsConfigMigrate(config: config)
    }

    func opsImportArchive(config: ServerConfig, archivePath: String) async throws -> OpsDiagnosticResult {
        try await concreteClient.opsImportArchive(config: config, archivePath: archivePath)
    }

    func opsImportUpload(config: ServerConfig, fileName: String, data: Data) async throws -> OpsDiagnosticResult {
        try await concreteClient.opsImportUpload(config: config, fileName: fileName, data: data)
    }

    func searchLocalModels(config: ServerConfig, query: String, limit: Int = 20) async throws -> [LocalModelSearchHit] {
        try await concreteClient.searchLocalModels(config: config, query: query, limit: limit)
    }

    func localModelRepoFiles(config: ServerConfig, repo: String) async throws -> [LocalModelRepoFile] {
        try await concreteClient.localModelRepoFiles(config: config, repo: repo)
    }

    func downloadBrowsedLocalModel(config: ServerConfig, repo: String, filename: String) async throws {
        try await concreteClient.downloadBrowsedLocalModel(config: config, repo: repo, filename: filename)
    }

    func localModelJobs(config: ServerConfig) async throws -> [LocalModelJob] {
        try await concreteClient.localModelJobs(config: config)
    }

    func pauseLocalModelDownload(config: ServerConfig, jobID: String) async throws {
        try await concreteClient.pauseLocalModelDownload(config: config, jobID: jobID)
    }

    func resumeLocalModelDownload(config: ServerConfig, jobID: String) async throws {
        try await concreteClient.resumeLocalModelDownload(config: config, jobID: jobID)
    }

    func quickstartLocalModels(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await concreteClient.quickstartLocalModels(config: config)
    }

    func installLocalModelRuntime(config: ServerConfig, runtime: String = "llama-server") async throws -> OpsDiagnosticResult {
        try await concreteClient.installLocalModelRuntime(config: config, runtime: runtime)
    }

    func sideloadLocalModel(config: ServerConfig, path: String, name: String? = nil) async throws {
        try await concreteClient.sideloadLocalModel(config: config, path: path, name: name)
    }

    func chatWorkspaces(config: ServerConfig, scan: Bool = false) async throws -> [ChatWorkspaceItem] {
        try await concreteClient.chatWorkspaces(config: config, scan: scan)
    }

    func fsDefaultCwd(config: ServerConfig) async throws -> String {
        try await concreteClient.fsDefaultCwd(config: config)
    }

    func fsList(config: ServerConfig, path: String) async throws -> WorkspaceFSListResponse {
        try await concreteClient.fsList(config: config, path: path)
    }

    func fsReadText(config: ServerConfig, path: String) async throws -> WorkspaceFSTextResponse {
        try await concreteClient.fsReadText(config: config, path: path)
    }

    func fsWriteText(config: ServerConfig, path: String, content: String) async throws {
        try await concreteClient.fsWriteText(config: config, path: path, content: content)
    }

    func fsGitRoot(config: ServerConfig, path: String) async throws -> String? {
        try await concreteClient.fsGitRoot(config: config, path: path)
    }

    func gatewayDrain(config: ServerConfig, cancel: Bool) async throws -> OpsDiagnosticResult {
        try await concreteClient.gatewayDrain(config: config, cancel: cancel)
    }

    func gatewayMigratePlan(config: ServerConfig) async throws -> GatewayMigratePlan {
        try await concreteClient.gatewayMigratePlan(config: config)
    }

    func gatewayMigrate(config: ServerConfig) async throws -> OpsDiagnosticResult {
        try await concreteClient.gatewayMigrate(config: config)
    }

    func gitBaseBranches(config: ServerConfig, path: String) async throws -> [String] {
        try await concreteClient.gitBaseBranches(config: config, path: path)
    }

    func gitFileDiff(config: ServerConfig, path: String, file: String) async throws -> String {
        try await concreteClient.gitFileDiff(config: config, path: path, file: file)
    }

    func gitGHAuthStatus(config: ServerConfig, refresh: Bool = false) async throws -> GitGHAuthStatus {
        try await concreteClient.gitGHAuthStatus(config: config, refresh: refresh)
    }

    func issueSpeakStreamTicket(config: ServerConfig) async throws -> String {
        let raw: JSONValue
        do {
            raw = try await concreteClient.sendJSONDecoding(
                config: config, path: "/api/webapp/socket-ticket?socket=speak-stream",
                method: "POST", endpoint: L10n.string("语音播报"), body: [:])
        } catch HermesError.unexpectedStatus(_, 404) {
            // 部分面板只提供原版通用 WS 票据；音频端点同样支持这种一次性凭证。
            return try await issueWebSocketTicket(config: config)
        }
        guard let ticket = raw.objectValue?["ticket"]?.stringValue, !ticket.isEmpty else {
            throw HermesError.decodingFailed(endpoint: L10n.string("语音播报"))
        }
        return ticket
    }

    func issueWebSocketTicket(config: ServerConfig) async throws -> String {
        try await concreteClient.issueWebSocketTicket(config: config)
    }
}

private struct AnyDecodableOK: Decodable {
    let ok: Bool?
}

private extension OpsDiagnosticResult {
    init(from okObj: AnyDecodableOK) {
        self.ok = okObj.ok ?? true
        self.pid = nil
        self.name = nil
        self.output = nil
        self.shareURL = nil
        self.path = nil
        self.message = "导入恢复已完成"
    }
}

// MARK: - 原生屏幕流 (/api/display/ws)
// 实时事件总线演示面已删（一期第 4 条）：真同步走
// GatewaySyncClient（/api/ws canonical + sessions.changed）。

/// Hermes 原生屏幕流桥接（经 /api/ws 调用 display.observe 拿一次性 display_ticket，直连 /api/display/ws）
@MainActor
enum HermesNativeDisplayBridge {
    struct TicketResult: Sendable {
        let displayWSURL: URL
        let viewerID: String?
        let leaseHolder: String?
    }

    static func requestDisplayTicket(appState: AppState) async throws -> TicketResult {
        guard let config = appState.config else {
            throw HermesError.sessionExpired
        }
        let wsTicket = try await appState.performAdmin { client, cfg in
            try await client.issueWebSocketTicket(config: cfg)
        }
        guard let controlURL = Self.webSocketURL(
            base: config.endpoint("/api/ws"),
            query: [URLQueryItem(name: "ticket", value: wsTicket)]
        ) else {
            throw HermesError.decodingFailed(endpoint: "原生屏幕流")
        }
        let task = URLSession.shared.webSocketTask(with: controlURL)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        let reqID = "obs-\(UUID().uuidString.prefix(8))"
        let payload = #"{"id":"\#(reqID)","method":"display.observe","params":{}}"#
        try await task.send(.string(payload))

        for _ in 0..<8 {
            let msg = try await task.receive()
            let text: String
            switch msg {
            case .string(let s): text = s
            case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
            @unknown default: continue
            }
            guard let data = text.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let resultObj = (json["result"] as? [String: Any]) ?? json
            if let displayTicket = (resultObj["display_ticket"] as? String) ?? (resultObj["ticket"] as? String),
               !displayTicket.isEmpty,
               let displayURL = Self.webSocketURL(
                   base: config.endpoint("/api/display/ws"),
                   query: [URLQueryItem(name: "display_ticket", value: displayTicket)]
               ) {
                return TicketResult(
                    displayWSURL: displayURL,
                    viewerID: resultObj["viewer_id"] as? String,
                    leaseHolder: resultObj["holder"] as? String
                )
            }
            if let errObj = json["error"] as? [String: Any],
               let errMsg = errObj["message"] as? String {
                throw HermesError.serverError(endpoint: "原生屏幕流", status: 400, code: errMsg)
            }
        }
        throw HermesError.decodingFailed(endpoint: "原生屏幕流")
    }

    static func webSocketURL(base: URL, query: [URLQueryItem]) -> URL? {
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        if comps.scheme == "https" { comps.scheme = "wss" }
        else if comps.scheme == "http" { comps.scheme = "ws" }
        var items = comps.queryItems ?? []
        items.append(contentsOf: query)
        comps.queryItems = items
        return comps.url
    }
}
