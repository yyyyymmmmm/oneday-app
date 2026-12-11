import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// Device-tool plugin leases (phase 3 item 5, D2):
/// grants live on the phone and default off — location,
/// calendar and reminders reuse DevicePreferences
/// agent-call switches; appearance has its own switch.
/// The connect card enables a grant in place. While the
/// app is foregrounded and connected, waiting leases are
/// claimed and executed through the existing dispatcher;
/// ungranted tools answer grant_required and are left
/// waiting (the card is the way in), never silently run.
/// Phone-away suspension/resume is the lease TTL itself;
/// real-device resume remains to be verified on device.
enum DeviceGrant {
    static let tools = ["location", "calendar", "reminders", "appearance"]

    static func isGranted(_ tool: String) -> Bool {
        switch tool {
        case "location":
            return DevicePreferences.agentCallEnabled(.location)
        case "calendar":
            return DevicePreferences.agentCallEnabled(.calendar)
        case "reminders":
            return DevicePreferences.agentCallEnabled(.reminders)
        case "appearance":
            return UserDefaults.standard.bool(
                forKey: "device.agentCall.appearance")
        default:
            return false
        }
    }

    static func setGranted(_ tool: String, _ on: Bool) {
        switch tool {
        case "location":
            DevicePreferences.setAgentCallEnabled(.location, on)
        case "calendar":
            DevicePreferences.setAgentCallEnabled(.calendar, on)
        case "reminders":
            DevicePreferences.setAgentCallEnabled(.reminders, on)
        case "appearance":
            UserDefaults.standard.set(
                on, forKey: "device.agentCall.appearance")
        default:
            break
        }
    }

    static func label(_ tool: String) -> String {
        switch tool {
        case "location": return L10n.string("位置")
        case "calendar": return L10n.string("日历")
        case "reminders": return L10n.string("提醒事项")
        case "appearance": return L10n.string("外观")
        default: return tool
        }
    }
}

struct DeviceLeaseRequest: Decodable, Sendable {
    let requestID: String
    let tool: String
    let params: [String: JSONValue]
    let status: String
    enum CodingKeys: String, CodingKey {
        case tool, params, status
        case requestID = "request_id"
    }
}

struct DeviceLeaseList: Decodable, Sendable {
    let requests: [DeviceLeaseRequest]
}

extension HermesClient {
    func deviceLeaseRequests(
        config: ServerConfig
    ) async throws -> [DeviceLeaseRequest] {
        let raw: DeviceLeaseList = try await getJSON(
            config: config,
            path: "/api/plugins/oneday/device/requests",
            endpoint: L10n.string("设备工具"),
            query: [URLQueryItem(name: "status", value: "waiting")])
        return raw.requests
    }

    func deviceLeaseClaim(
        config: ServerConfig, requestID: String
    ) async throws {
        try await sendJSON(
            config: config,
            path: "/api/plugins/oneday/device/requests/\(requestID)/claim",
            method: "POST",
            endpoint: L10n.string("设备工具"), body: [:])
    }

    func deviceLeaseResult(
        config: ServerConfig, requestID: String,
        result: [String: JSONValue]
    ) async throws {
        try await sendJSON(
            config: config,
            path: "/api/plugins/oneday/device/requests/\(requestID)/result",
            method: "POST",
            endpoint: L10n.string("设备工具"), body: result)
    }
}

@MainActor
final class DeviceLeasePoller {
    private var task: Task<Void, Never>?
    private weak var appState: AppState?

    func start(appState: AppState) {
        self.appState = appState
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                let delay = await self?.tick() ?? 60
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// One poll round; returns seconds until the next.
    /// Plugin absent (404) backs off a minute.
    private func tick() async -> Double {
        guard let appState, appState.config != nil,
              !appState.isDemo
        else { return 15 }
        do {
            let waiting = try await appState.performAdmin {
                client, config in
                guard let hermes = client as? HermesClient else {
                    return [DeviceLeaseRequest]()
                }
                return try await hermes.deviceLeaseRequests(
                    config: config)
            }
            for request in waiting {
                await handle(request, appState: appState)
            }
            return waiting.isEmpty ? 10 : 2
        } catch {
            return 60
        }
    }

    private func handle(
        _ request: DeviceLeaseRequest, appState: AppState
    ) async {
        guard DeviceGrant.isGranted(request.tool) else {
            // Grant lives on the phone: leave the lease
            // waiting; the connect card enables it in
            // place and the next round picks it up.
            return
        }
        do {
            try await appState.performAdmin { client, config in
                guard let hermes = client as? HermesClient else {
                    return
                }
                try await hermes.deviceLeaseClaim(
                    config: config, requestID: request.requestID)
            }
        } catch {
            return
        }
        let result = await execute(request, appState: appState)
        try? await appState.performAdmin { client, config in
            guard let hermes = client as? HermesClient else {
                return
            }
            try await hermes.deviceLeaseResult(
                config: config, requestID: request.requestID,
                result: result)
        }
    }

    private func execute(
        _ request: DeviceLeaseRequest, appState: AppState
    ) async -> [String: JSONValue] {
        if request.tool == "appearance" {
            return executeAppearance(request.params)
        }
        let toolName: String
        var arguments = request.params
        switch request.tool {
        case "location":
            toolName = "location_current"
        case "calendar":
            toolName = "calendar_list_events"
            if arguments["start"] == nil || arguments["end"] == nil {
                let start = Calendar.current.startOfDay(for: Date())
                let formatter = ISO8601DateFormatter()
                arguments["start"] = .string(
                    formatter.string(from: start))
                arguments["end"] = .string(
                    formatter.string(
                        from: start.addingTimeInterval(86_400)))
            }
        case "reminders":
            toolName = "reminders_list"
        default:
            return ["ok": .bool(false),
                    "error": .string("unknown_tool")]
        }
        let call = DeviceIncomingCall(
            callId: request.requestID, tool: toolName,
            arguments: arguments,
            createdAt: Date().timeIntervalSince1970, kind: nil)
        let outcome = await appState.deviceSession.dispatcher
            .execute(
                call: call,
                permissions: DevicePermissions.currentStates(),
                agentCallEnabled: [
                    .location: DeviceGrant.isGranted("location"),
                    .calendar: DeviceGrant.isGranted("calendar"),
                    .reminders: DeviceGrant.isGranted("reminders"),
                ])
        if let result = outcome.result {
            return ["ok": .bool(true), "result": result]
        }
        return ["ok": .bool(false),
                "error": .string(
                    outcome.error?.message ?? "device_unreachable"),
                "retryable": .bool(true)]
    }

    /// Appearance tool: read or set the appearance mode
    /// (the set_appearance gap left by the retired
    /// client-tool channel).
    private func executeAppearance(
        _ params: [String: JSONValue]
    ) -> [String: JSONValue] {
        let key = AppearanceStorageKeys.appearanceMode
        if case .string(let mode)? = params["mode"] {
            guard AppearanceMode(rawValue: mode) != nil else {
                return ["ok": .bool(false),
                        "error": .string("invalid_mode")]
            }
            UserDefaults.standard.set(mode, forKey: key)
            return ["ok": .bool(true),
                    "result": .object(["mode": .string(mode)])]
        }
        let current = UserDefaults.standard.string(forKey: key)
            ?? AppearanceMode.system.rawValue
        return ["ok": .bool(true),
                "result": .object(["mode": .string(current)])]
    }
}

/// Connect card: in-place grant switches for the four
/// device tools (default off, grant lives on the phone).
struct DeviceConnectCardView: View {
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Text(L10n.string("允许智能体使用本机能力"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
            ForEach(DeviceGrant.tools, id: \.self) { tool in
                Toggle(
                    DeviceGrant.label(tool),
                    isOn: Binding(
                        get: {
                            _ = revision
                            return DeviceGrant.isGranted(tool)
                        },
                        set: { on in
                            DeviceGrant.setGranted(tool, on)
                            revision += 1
                        }
                    )
                )
                .font(.footnote)
            }
            Text(L10n.string(
                "默认关闭。开启后智能体才能通过插件调用对应能力；系统权限仍由 iOS 把关。"))
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.cardSurface,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard)
        )
    }
}
