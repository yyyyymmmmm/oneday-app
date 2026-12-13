import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 以 Hermes VALID_REASONING_EFFORTS 为顺序，再按当前模型声明收窄。
enum ReasoningEffortLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "关闭"
        case .minimal: return "极简"
        case .low: return "轻度"
        case .medium: return "均衡"
        case .high: return "深度"
        case .xhigh: return "超深"
        case .max: return "极限"
        case .ultra: return "极致"
        }
    }

    var shortBadge: String {
        switch self {
        case .none: return "Off"
        case .minimal: return "Min"
        case .low: return "Low"
        case .medium: return "Med"
        case .high: return "High"
        case .xhigh: return "XHigh"
        case .max: return "Max"
        case .ultra: return "Ultra"
        }
    }

    var subtitle: String {
        switch self {
        case .none: return "请求关闭额外推理"
        case .minimal: return "最短链路校验，适合简单问答"
        case .low: return "快速推理，兼顾响应速度与准确度"
        case .medium: return "默认推荐，平衡深度与延迟"
        case .high: return "适合复杂代码、架构与多步分析"
        case .xhigh: return "适合需要深入推演的复杂问题"
        case .max: return "为高难度任务分配更多推理预算"
        case .ultra: return "最高推理档位，可能增加耗时和费用"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "bolt.slash"
        case .minimal: return "hare"
        case .low: return "gauge.with.dots.needle.33percent"
        case .medium: return "gauge.with.dots.needle.50percent"
        case .high: return "gauge.with.dots.needle.67percent"
        case .xhigh: return "gauge.with.dots.needle.100percent"
        case .max: return "flame.fill"
        case .ultra: return "flame.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .none: return DesignTokens.secondaryText
        case .minimal: return DesignTokens.success
        case .low: return DesignTokens.accent
        case .medium: return DesignTokens.accent
        case .high, .xhigh: return DesignTokens.warning
        case .max, .ultra: return DesignTokens.systemPurple
        }
    }
}

struct ReasoningModelCapabilities: Equatable {
    let levels: [ReasoningEffortLevel]
    let fast: Bool
    let provider: String?

    init?(model: String, options: JSONValue) {
        guard !model.isEmpty, let root = options.objectValue,
              root["model"]?.stringValue == model else { return nil }
        let providers = root["providers"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let slug = root["provider"]?.stringValue
        let row = providers.first { $0["is_current"]?.boolValue == true }
            ?? providers.first { slug != nil && $0["slug"]?.stringValue == slug }
        provider = row?["slug"]?.stringValue ?? slug
        let caps = row?["capabilities"]?.objectValue?[model]?.objectValue ?? [:]
        fast = caps["fast"]?.boolValue == true
        let declared = caps["reasoning_efforts"]?.arrayValue?.compactMap { $0.stringValue?.lowercased() } ?? []
        levels = ReasoningEffortLevel.allCases.filter { level in
            guard caps["reasoning"]?.boolValue != false else { return false }
            if level == .none { return caps["can_disable_reasoning"]?.boolValue != false }
            return declared.isEmpty || declared.contains(level.rawValue)
        }
    }
}

enum ReasoningConfigChange: Equatable {
    case effort(ReasoningEffortLevel)
    case fast(Bool)

    func patch(model: String) -> [String: JSONValue] {
        let agent: [String: JSONValue]
        switch self {
        case .effort(let level):
            agent = ["reasoning_overrides": .object([model: .string(level.rawValue)])]
        case .fast(let on):
            agent = ["service_tier": .string(on ? "fast" : "")]
        }
        return ["agent": .object(agent)]
    }

    func confirmed(model: String, config: [String: JSONValue]) -> Bool {
        let agent = config["agent"]?.objectValue
        switch self {
        case .effort(let level):
            return Self.level(agent?["reasoning_overrides"]?.objectValue?[model]) == level
        case .fast(let on):
            guard let tier = agent?["service_tier"]?.stringValue else { return false }
            return Self.fastState(tier) == on
        }
    }

    static func fastState(_ tier: String) -> Bool? {
        switch tier.lowercased() {
        case "fast", "priority", "on": return true
        case "", "normal", "default", "off", "standard", "none": return false
        default: return nil
        }
    }

    static func level(_ value: JSONValue?) -> ReasoningEffortLevel? {
        if value?.boolValue == false || value?.objectValue?["enabled"]?.boolValue == false {
            return ReasoningEffortLevel.none
        }
        let raw = value?.stringValue ?? value?.objectValue?["effort"]?.stringValue
        guard let word = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        if ["disabled", "false"].contains(word) { return ReasoningEffortLevel.none }
        return ReasoningEffortLevel(rawValue: word)
    }
}

@MainActor
@Observable
final class ReasoningEffortStore {
    private(set) var capabilities: ReasoningModelCapabilities?
    private(set) var selected: ReasoningEffortLevel?
    private(set) var fast: Bool?
    private(set) var message: String?
    private(set) var busy = false
    private(set) var loadedModel: String?
    private var owner: UUID?

    func summaryBadge(for model: String) -> String {
        guard loadedModel == model else { return "查看" }
        return selected?.title ?? "跟随配置"
    }

    private func snapshot(model: String, app: AppState) async throws -> ReasoningModelCapabilities {
        let options = try await app.performAdmin { client, config in
            try await client.modelOptionsRaw(config: config)
        }
        guard let route = ReasoningModelCapabilities(model: model, options: options) else {
            throw HermesError.decodingFailed(endpoint: "当前模型")
        }
        return route
    }

    private func adopt(_ config: [String: JSONValue], model: String) {
        let agent = config["agent"]?.objectValue
        selected = ReasoningConfigChange.level(agent?["reasoning_overrides"]?.objectValue?[model])
        fast = ReasoningConfigChange.fastState(agent?["service_tier"]?.stringValue ?? "")
        loadedModel = model
    }

    func refresh(model: String, app: AppState) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        owner = app.accountGeneration
        capabilities = nil
        selected = nil
        loadedModel = nil
        message = nil
        do {
            let route = try await snapshot(model: model, app: app)
            guard owner == app.accountGeneration else { return }
            let config = try await app.readDashboardConfig()
            guard owner == app.accountGeneration else { return }
            capabilities = route
            adopt(config, model: model)
        } catch {
            message = "无法确认当前模型和配置，请返回模型页刷新后重试。"
        }
    }

    func apply(_ change: ReasoningConfigChange, model: String, app: AppState) async {
        guard !busy, loadedModel == model, owner == app.accountGeneration, let route = capabilities else { return }
        switch change {
        case .effort(let level): guard route.levels.contains(level) else { return }
        case .fast: guard route.fast, fast != nil else { return }
        }
        busy = true
        message = "正在保存并核对服务器配置…"
        defer { busy = false }
        var written = false
        do {
            guard try await snapshot(model: model, app: app) == route,
                  owner == app.accountGeneration else {
                capabilities = nil
                message = "当前模型或能力已变化，请刷新后重试。"
                return
            }
            try await app.applyDashboardConfig(change.patch(model: model))
            written = true
            guard owner == app.accountGeneration else { return }
            let config = try await app.readDashboardConfig()
            guard owner == app.accountGeneration else { return }
            adopt(config, model: model)
            guard change.confirmed(model: model, config: config) else {
                message = "服务器回读与选择不一致，已显示服务器配置。"
                return
            }
            message = "服务器配置已核对。实际推理强度由模型和服务商决定。"
            Haptics.success()
        } catch {
            message = written ? "服务器已接收，暂时无法核对配置，请下拉刷新。" : "保存未确认，请下拉刷新后重试。"
            if written { loadedModel = nil; selected = nil; fast = nil }
        }
    }
}

struct ReasoningEffortSheet: View {
    @Environment(AppState.self) private var appState
    let modelName: String
    let store: ReasoningEffortStore

    var body: some View {
        List {
            if store.busy { ProgressView() }
            if let message = store.message {
                Text(message).font(.footnote).foregroundStyle(DesignTokens.secondaryText)
            }
            if let route = store.capabilities, store.loadedModel == modelName {
                if route.fast {
                    Section {
                        if let isFast = store.fast {
                            Toggle(isOn: Binding(
                                get: { isFast },
                                set: { value in
                                    Task { await store.apply(.fast(value), model: modelName, app: appState) }
                                }
                            )) {
                                Text("Fast 快速通道")
                            }
                        } else {
                            Text("当前使用高级服务档位，请在 Hermes 中调整。")
                        }
                    } header: {
                        SettingsSectionHeader("响应速度")
                    } footer: {
                        Text("Fast 是当前档案的共享配置，可能增加服务商费用。")
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                }
                Section {
                    if route.levels.isEmpty {
                        Text("该模型未提供可调节的推理档位。")
                    }
                    ForEach(route.levels) { level in
                        Button {
                            Haptics.selection()
                            Task { await store.apply(.effort(level), model: modelName, app: appState) }
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                SettingsRowIcon(symbol: level.symbol, color: level.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(level.title)
                                            .font(.rowTitleL)
                                            .foregroundStyle(DesignTokens.primaryText)
                                        Text(level.shortBadge)
                                            .font(.caption2.monospaced().weight(.semibold))
                                            .foregroundStyle(level.tint)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(level.tint.opacity(0.12), in: Capsule())
                                    }
                                    Text(level.subtitle)
                                        .font(.footnote)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                                Spacer()
                                if store.selected == level {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(DesignTokens.accent)
                                }
                            }
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    SettingsSectionHeader(L10n.format("推理强度 · %@", modelName))
                } footer: {
                    Text("推理档位按模型保存。未单独设置时沿用 Hermes 配置。现有对话可能保留自己的设置。")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .disabled(store.busy)
        .settingsListLayout()
        .navigationTitle("推理与响应速度")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: modelName) { await store.refresh(model: modelName, app: appState) }
        .refreshable { await store.refresh(model: modelName, app: appState) }
    }
}
