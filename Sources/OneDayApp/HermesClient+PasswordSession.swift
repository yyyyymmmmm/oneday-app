import Foundation
import OneDayCore

/// cookie 抽取纯逻辑（钉测覆盖 __Host-/__Secure-
/// 前缀与 gateway 后缀变体）。只认 hermes_session_*
/// 三件，pkce/signin 临时 cookie 永不冒充会话。
enum PasswordSessionCookieExtractor {
    struct CookieValue: Equatable {
        let name: String
        let value: String
        let expiresAt: Double?
        let domain: String
    }

    static func tokens(
        from cookies: [CookieValue],
        host: String?,
        fallbackProvider: String
    ) -> PasswordSessionTokens? {
        func pick(_ marker: String) -> CookieValue? {
            cookies
                .filter { cookie in
                    let name = cookie.name.lowercased()
                    guard name.contains(marker),
                          !name.contains("pkce"),
                          !name.contains("signin"),
                          !cookie.value.isEmpty else { return false }
                    guard let host, !host.isEmpty else { return true }
                    let domain = cookie.domain
                        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        .lowercased()
                    let cleanHost = host.lowercased()
                    return domain.isEmpty
                        || cleanHost == domain
                        || cleanHost.hasSuffix("." + domain)
                }
                .sorted { score($0.name, marker: marker) > score($1.name, marker: marker) }
                .first
        }
        guard let access = pick("hermes_session_at"),
              let refresh = pick("hermes_session_rt") else {
            return nil
        }
        let providerCookie = pick("hermes_session_provider")
        return PasswordSessionTokens(
            accessToken: access.value,
            refreshToken: refresh.value,
            expiresAt: access.expiresAt,
            provider: providerCookie?.value.isEmpty == false
                ? providerCookie!.value : fallbackProvider,
            accessCookieName: access.name,
            refreshCookieName: refresh.name,
            providerCookieName: providerCookie?.name
        )
    }

    static func score(_ rawName: String, marker: String) -> Int {
        var name = rawName.lowercased()
        for prefix in ["__host-", "__secure-"] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        if name == marker { return 100 }
        if name.hasPrefix(marker + "_") { return 80 }
        if name.contains(marker) { return 50 }
        return 0
    }
}

private struct PasswordSessionRefreshResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Double?
    let provider: String?
    let userID: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresAt = "expires_at"
        case provider
        case userID = "user_id"
    }
}

private final class PasswordSessionRedirectStopper:
    NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension HermesClient {
    func loginPasswordSession(
        config: ServerConfig, username: String, password: String
    ) async throws -> PasswordSessionTokens? {
        let providerID = await resolvePasswordAuthProvider(config: config)
        var request = URLRequest(url: config.endpoint("/auth/password-login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "provider": providerID,
            "username": username,
            "password": password,
            "next": "",
        ])
        let (_, http) = try await dataRequest(request, retryIdempotent: false)
        switch http.statusCode {
        case 200...299:
            return currentPasswordSession(
                config: config, fallbackProvider: providerID
            )
        case 401, 403:
            throw HermesError.loginRejected
        case 429:
            throw HermesError.loginRateLimited
        default:
            throw HermesError.loginFailed(status: http.statusCode)
        }
    }

    func currentPasswordSession(
        config: ServerConfig
    ) -> PasswordSessionTokens? {
        currentPasswordSession(config: config, fallbackProvider: "basic")
    }

    private func currentPasswordSession(
        config: ServerConfig, fallbackProvider: String
    ) -> PasswordSessionTokens? {
        guard let storage = session.configuration.httpCookieStorage else {
            return nil
        }
        let values = (storage.cookies ?? []).map {
            PasswordSessionCookieExtractor.CookieValue(
                name: $0.name,
                value: $0.value,
                expiresAt: $0.expiresDate?.timeIntervalSince1970,
                domain: $0.domain
            )
        }
        return PasswordSessionCookieExtractor.tokens(
            from: values,
            host: config.endpoint("/auth/password-login").host,
            fallbackProvider: fallbackProvider
        )
    }

    func refreshPasswordSession(
        config: ServerConfig,
        tokens: PasswordSessionTokens
    ) async throws -> PasswordSessionTokens {
        var request = URLRequest(url: config.endpoint("/auth/native/refresh"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "refresh_token": tokens.refreshToken,
            "provider": tokens.provider,
        ])
        // refresh 轮换非幂等：绝不自动重试，防 reuse
        // detection 把整链吊销。
        let (data, http) = try await dataRequest(
            request, retryIdempotent: false
        )
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HermesError.sessionExpired
            }
            throw HermesError.fromHTTPResponse(
                endpoint: L10n.string("登录续期"),
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        let decoded: PasswordSessionRefreshResponse
        do {
            decoded = try decoder.decode(
                PasswordSessionRefreshResponse.self, from: data
            )
        } catch {
            throw HermesError.decodingFailed(
                endpoint: L10n.string("登录续期")
            )
        }
        let refreshed = PasswordSessionTokens(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken,
            expiresAt: decoded.expiresAt,
            provider: decoded.provider ?? tokens.provider,
            userID: decoded.userID ?? tokens.userID,
            accessCookieName: tokens.accessCookieName,
            refreshCookieName: tokens.refreshCookieName,
            providerCookieName: tokens.providerCookieName
        )
        updatePasswordSessionCookies(config: config, tokens: refreshed)
        return refreshed
    }

    /// cookie 回装：Keychain 会话 → jar（与 refresh
    /// 后同步同一安装口，抄 HQ 恢复时装回 jar）。
    func restorePasswordSessionCookies(
        config: ServerConfig, tokens: PasswordSessionTokens
    ) {
        updatePasswordSessionCookies(config: config, tokens: tokens)
    }

    /// native refresh 不下发 Set-Cookie；共享 cookie
    /// 存储必须同步新 AT/RT，否则仪表盘请求带旧 RT
    /// 触发服务端刷新与 reuse detection。
    func updatePasswordSessionCookies(
        config: ServerConfig, tokens: PasswordSessionTokens
    ) {
        guard let storage = session.configuration.httpCookieStorage,
              let host = config.endpoint("/auth/password-login").host
        else { return }
        let existing = storage.cookies ?? []
        func replace(
            marker: String, preferredName: String?,
            value: String, expiresAt: Double?
        ) {
            let candidates = existing.filter {
                $0.name.lowercased().contains(marker)
                    && !$0.name.lowercased().contains("pkce")
                    && !$0.name.lowercased().contains("signin")
            }
            let target = candidates.first { $0.name == preferredName }
                ?? candidates.sorted {
                    PasswordSessionCookieExtractor.score($0.name, marker: marker)
                        > PasswordSessionCookieExtractor.score($1.name, marker: marker)
                }.first
            let name = target?.name ?? preferredName ?? marker
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: target?.domain ?? host,
                .path: target?.path ?? "/",
            ]
            if target?.isSecure == true {
                properties[.secure] = "TRUE"
            }
            if let expiresAt {
                properties[.expires] = Date(
                    timeIntervalSince1970: expiresAt
                )
            } else if let oldExpiry = target?.expiresDate {
                properties[.expires] = oldExpiry
            }
            if let target { storage.deleteCookie(target) }
            if let cookie = HTTPCookie(properties: properties) {
                storage.setCookie(cookie)
            }
        }
        replace(
            marker: "hermes_session_at",
            preferredName: tokens.accessCookieName,
            value: tokens.accessToken,
            expiresAt: tokens.expiresAt
        )
        replace(
            marker: "hermes_session_rt",
            preferredName: tokens.refreshCookieName,
            value: tokens.refreshToken,
            expiresAt: nil
        )
        replace(
            marker: "hermes_session_provider",
            preferredName: tokens.providerCookieName,
            value: tokens.provider,
            expiresAt: nil
        )
    }

    func logoutPasswordSession(
        config: ServerConfig, tokens: PasswordSessionTokens?, pushInstallation: UUID?
    ) async {
        let effective = tokens ?? currentPasswordSession(config: config)
        guard let effective else {
            clearCookies(config: config)
            return
        }
        var request = URLRequest(url: config.endpoint("/auth/logout"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        let pairs = [
            (effective.accessCookieName ?? "hermes_session_at", effective.accessToken),
            (effective.refreshCookieName ?? "hermes_session_rt", effective.refreshToken),
            (effective.providerCookieName ?? "hermes_session_provider", effective.provider),
        ]
        request.setValue(
            pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; "),
            forHTTPHeaderField: "Cookie"
        )
        // ephemeral + 不处理 cookie：本地清理与用户
        // 立刻重连都不会被登出响应清掉新会话。
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        let stopper = PasswordSessionRedirectStopper()
        let logoutSession = URLSession(
            configuration: configuration,
            delegate: stopper,
            delegateQueue: nil
        )
        if let pushInstallation {
            let route = HodiePluginRoutes.removePush(pushInstallation)
            var removal = request
            removal.url = config.endpoint(route.path)
            removal.httpMethod = route.method
            _ = try? await logoutSession.data(for: removal)
        }
        _ = try? await logoutSession.data(for: request)
        logoutSession.invalidateAndCancel()
    }
}
