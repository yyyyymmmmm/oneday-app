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

/// 连接自检编排（DESIGN §357）：一轮约 8 个只读 GET
/// 并发取数、逐项隔离——一项失败只落该项的失败分
/// 型，不拖整面；结论合成走 Core 纯函数
/// SelfCheckReportBuilder，本层只管取数与
/// HermesError → SelfCheckFailure 的映射。服务端零
/// 写请求；整轮结论落留痕供设置行副题读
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
        apiKey: String?
    ) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        async let healthFetch = Self.fetch {
            try await client.health(config: config)
        }
        async let statusFetch = Self.fetch {
            try await client.status(config: config)
        }

        // 纯官方 Hermes 模式：仅探测官方原生四面（health / status / capabilities / healthDetailed），
        // 不再探测已废除的私有补丁路由（/v1/approvals、/v1/grants、/v1/reactions）。
        let capabilitiesFetch: SelfCheckFetch<CapabilitiesResponse>
        let detailedFetch: SelfCheckFetch<HealthDetailedResponse>
        if let apiKey {
            async let capsFetch = Self.fetch {
                try await client.capabilities(
                    config: config, apiKey: apiKey
                )
            }
            async let detFetch = Self.fetch {
                try await client.healthDetailed(
                    config: config, apiKey: apiKey
                )
            }
            capabilitiesFetch = await capsFetch
            detailedFetch = await detFetch
        } else {
            capabilitiesFetch = .failure(.missingCredentials)
            detailedFetch = .failure(.missingCredentials)
        }

        let built = SelfCheckReportBuilder.build(
            health: await healthFetch,
            capabilities: capabilitiesFetch,
            detailed: detailedFetch,
            status: await statusFetch,
            approvals: .failure(.httpStatus(404)),
            grants: .failure(.httpStatus(404)),
            reactionsProbe: nil,
            checkedAt: Date()
        )
        report = built
        summaryStore.save(SelfCheckSummary(
            date: built.checkedAt, serverBase: config.baseString,
            word: built.overallWord, warnCount: built.warnCount
        ))
    }

    /// 纯原生 Hermes 模式下已停用旧伴生 `/v1/reactions/*` 路由探针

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

    /// HermesError → 自检失败分型：密钥被拒单列（呈
    /// 现给「密钥」行）、带码错误连码（投影不可用等
    /// 专属分型在 Core 合成处认码）、其余归传输失败
    nonisolated static func classify(_ error: Error) -> SelfCheckFailure {
        guard let error = error as? HermesError else {
            return .unreachable
        }
        switch error {
        case .apiKeyRejected, .loginRejected:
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
