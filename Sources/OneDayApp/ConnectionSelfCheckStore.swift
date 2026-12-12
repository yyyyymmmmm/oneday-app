import Foundation
import OneDayCore

/// 自检留痕（DESIGN §357）：每台服务器只存最近一次自
/// 检的结论摘要（一词结论＋异常数＋时间），原始回文
/// 永不落盘。归宿与 HealthSummaryStore 同式
/// （UserDefaults JSON）；设置根行副题与自检面共读
/// 同一份（shared）
@MainActor
@Observable
final class SelfCheckSummaryStore {
    static let shared = SelfCheckSummaryStore()

    private let defaults: UserDefaults
    private var summaries: [String: SelfCheckSummary] = [:]

    private static let defaultsKey = "selfcheck.lastSummary.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(
               [String: SelfCheckSummary].self, from: data
           ) {
            summaries = decoded
        }
    }

    func summary(for serverBase: String?) -> SelfCheckSummary? {
        guard let serverBase else { return nil }
        return summaries[serverBase]
    }

    func save(_ summary: SelfCheckSummary) {
        summaries[summary.serverBase] = summary
        if let data = try? JSONEncoder().encode(summaries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// 自检与聊天共用 Dashboard 身份，登录页只检查公共状态。
@MainActor
@Observable
/// §416 新鲜度普查豁免：自检面——显式触发汇总，无读触发全量拉取（判定表见 DESIGN §416）
final class ConnectionSelfCheckStore {
    private(set) var report: SelfCheckReport?
    private(set) var isRunning = false

    private let summaryStore: SelfCheckSummaryStore

    init(summaryStore: SelfCheckSummaryStore = .shared) {
        self.summaryStore = summaryStore
    }

    /// 跑一轮自检（重入不双跑：首入/下拉/按钮三路同源）
    func run(
        client: HermesClientProtocol, config: ServerConfig,
        validateSession: (@MainActor () async throws -> Void)? = nil
    ) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        async let statusFetch = Self.fetch {
            try await client.status(config: config)
        }
        let credential: SelfCheckFetch<Void>
        if let validateSession {
            do {
                try await validateSession()
                credential = .success(())
            } catch is CancellationError {
                return
            } catch {
                credential = .failure(Self.classify(error))
            }
        } else {
            credential = .notAttempted
        }
        let status = await statusFetch
        guard !Task.isCancelled else { return }
        let built = SelfCheckReportBuilder.dashboard(
            status: status, credential: credential, checkedAt: Date()
        )
        report = built
        summaryStore.save(SelfCheckSummary(
            date: built.checkedAt, serverBase: config.baseString,
            word: built.overallWord, warnCount: built.warnCount
        ))
    }

    /// 取数一口：成败收成 SelfCheckFetch，失败按
    /// HermesError 分型（与呈现层共用同一口径）
    private nonisolated static func fetch<T>(
        _ body: () async throws -> T
    ) async -> SelfCheckFetch<T> {
        do {
            return .success(try await body())
        } catch {
            return .failure(classify(error))
        }
    }

    nonisolated static func classify(_ error: Error) -> SelfCheckFailure {
        guard let error = error as? HermesError else {
            return .unreachable
        }
        switch error {
        case .apiKeyRejected, .loginRejected, .sessionExpired,
             .unexpectedStatus(_, 401), .serverError(_, 401, _):
            return .unauthorized
        case .healthCheckFailed(let status),
             .unexpectedStatus(_, let status),
             .loginFailed(let status):
            return .httpStatus(status)
        case .serverError(_, _, let code):
            return .serverCode(code)
        case .decodingFailed:
            return .decoding
        default:
            return .unreachable
        }
    }
}
