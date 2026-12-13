import Foundation

/// 只展示当前服务器的默认模型。没有默认项时，供用户明确选择已配置的服务商。
public struct FirstRunModelTarget: Equatable, Sendable {
    public let model: String
    public let provider: ProviderRegistry.Entry?
    public let needsAssignment: Bool

    public init?(
        assignment: MainModelAssignment?, configuredModel: String?,
        providers: [ProviderRegistry.Entry]
    ) {
        let current = [assignment?.model, configuredModel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let named: ProviderRegistry.Entry?
        if case .named(let name) = assignment?.owner {
            named = providers.first { $0.id == name }
        } else {
            named = nil
        }
        if let current {
            model = current
            provider = named
            needsAssignment = false
            return
        }

        // 这里只是候选，用户确认「设为默认」前不能报告配置完成。
        let candidates = named.map { [$0] } ?? providers
        for entry in candidates {
            guard let url = entry.baseURL, !url.isEmpty,
                  let candidate = entry.models.first(where: {
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }) else { continue }
            model = candidate
            provider = entry
            needsAssignment = true
            return
        }
        return nil
    }
}

/// 同一服务器重登时不再重复展示欢迎页。
public enum FirstRunOnboardingPersistence {
    private static let completedServersKey = "oneday.firstRunOnboarding.completedServers.v1"

    public static func normalizedServerKey(_ baseURL: String) -> String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    /// Call after successful authentication, with the last server captured before login updates it.
    /// Older installs may have connected before the onboarding preference existed.
    public static func shouldOfferSetup(for baseURL: String, previousServer: String?,
                                        defaults: UserDefaults = .standard) -> Bool {
        let key = normalizedServerKey(baseURL)
        guard !key.isEmpty, previousServer.map(normalizedServerKey) != key else { return false }
        return !isCompleted(for: baseURL, defaults: defaults)
    }

    public static func isCompleted(
        for baseURL: String,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let key = normalizedServerKey(baseURL)
        guard !key.isEmpty else { return false }
        let set = Set(defaults.stringArray(forKey: completedServersKey) ?? [])
        return set.contains(key)
    }

    public static func markCompleted(
        for baseURL: String,
        defaults: UserDefaults = .standard
    ) {
        let key = normalizedServerKey(baseURL)
        guard !key.isEmpty else { return }
        var set = Set(defaults.stringArray(forKey: completedServersKey) ?? [])
        set.insert(key)
        defaults.set(Array(set).sorted(), forKey: completedServersKey)
    }

    public static func reset(
        for baseURL: String,
        defaults: UserDefaults = .standard
    ) {
        let key = normalizedServerKey(baseURL)
        guard !key.isEmpty else { return }
        var set = Set(defaults.stringArray(forKey: completedServersKey) ?? [])
        set.remove(key)
        defaults.set(Array(set).sorted(), forKey: completedServersKey)
    }
}
