import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 只有本账号同意且系统权限依然有效的能力才能上报。
enum DeviceGrant {
    static let tools = ["location", "calendar", "reminders", "appearance"]
    static let writes = ["calendar_write", "reminders_write", "appearance_write"]

    static func available(
        permissions: [DeviceSourceID: DevicePermissionState],
        enabled: (String) -> Bool = DevicePreferences.grantEnabled
    ) -> [String] {
        let reads = tools.filter { tool in
            if !enabled(tool) { return false }
            if tool == "appearance" { return true }
            guard let source = DeviceSourceID(rawValue: tool) else { return false }
            return permissions[source]?.isUsable == true
        }
        return reads + writes.filter {
            reads.contains(String($0.dropLast("_write".count))) && enabled($0)
        }
    }

    @MainActor static var current: [String] {
        available(permissions: DevicePermissions.currentStates())
    }

    static func label(_ tool: String) -> String {
        switch tool {
        case "location": return L10n.string("获取位置和搜索地点")
        case "calendar": return L10n.string("读取日历")
        case "reminders": return L10n.string("读取提醒事项")
        case "appearance": return L10n.string("查看有天外观")
        case "calendar_write": return L10n.string("允许新建和修改日程")
        case "reminders_write": return L10n.string("允许新建和完成提醒")
        case "appearance_write": return L10n.string("允许切换有天外观")
        default: return tool
        }
    }
}

/// 插件参数和原生执行器的唯一映射。显式 action 决定读写，不从参数猜测。
struct DeviceLeaseAction: Sendable {
    let name: String
    let grant: String
    let arguments: [String: JSONValue]

    init?(tool: String, params: [String: JSONValue]) {
        var args = params
        guard case .string(let action)? = args.removeValue(forKey: "action") else { return nil }
        switch (tool, action) {
        case ("location", "current"): name = "location_current"
        case ("location", "search_places"): name = "location_search_places"
        case ("location", "geocode"): name = "location_geocode"
        case ("calendar", "list"):
            name = "calendar_list_events"
            guard (args["start"] == nil) == (args["end"] == nil) else { return nil }
            if args["start"] == nil {
                let calendar = Calendar.current
                let start = calendar.startOfDay(for: Date())
                guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
                args["start"] = .string(DeviceISO8601.format(start))
                args["end"] = .string(DeviceISO8601.format(end))
            }
        case ("calendar", "create"): name = "calendar_create_event"
        case ("calendar", "update"): name = "calendar_update_event"
        case ("reminders", "list"): name = "reminders_list"
        case ("reminders", "create"): name = "reminders_create"
        case ("reminders", "complete"): name = "reminders_complete"
        case ("appearance", "get") where args.isEmpty: name = "appearance_get"
        case ("appearance", "set"): name = "appearance_set"
        default: return nil
        }
        if name == "appearance_set" || DeviceToolRegistry.spec(name)?.isWrite == true {
            guard case .string(let key)? = args.removeValue(forKey: "idempotency_key"),
                  !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  key.count <= 128, args["idempotencyKey"] == nil else { return nil }
            grant = tool + "_write"
            args["idempotencyKey"] = .string(key)
        } else {
            grant = tool
        }
        arguments = args
    }
}

struct DeviceLeaseRequest: Decodable, Sendable {
    let requestID: String
    let tool: String
    let params: [String: JSONValue]
    let status: String
    let installation: String
    let claimID: String?
    let expiresAt: TimeInterval
    let result: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case tool, params, status, installation, result
        case requestID = "request_id"
        case claimID = "claim_id"
        case expiresAt = "expires_at"
    }

    func canClaim(on device: String, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        installation == device && status == "waiting" && expiresAt > now
            && requestID.utf8.count == 32
            && requestID.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func matches(_ request: Self) -> Bool {
        requestID == request.requestID && installation == request.installation
            && tool == request.tool && params == request.params
    }

    func confirms(_ request: Self, token: String) -> Bool {
        status == "claimed" && claimID == token && matches(request)
            && expiresAt > Date().timeIntervalSince1970
    }
}

struct DeviceLeaseList: Decodable, Sendable {
    let requests: [DeviceLeaseRequest]
}

extension HermesClient {
    func deviceLeaseRequests(
        config: ServerConfig, device: String, grants: [String]
    ) async throws -> [DeviceLeaseRequest] {
        let raw: DeviceLeaseList = try await getJSON(
            config: config, path: "/api/plugins/oneday/device/requests",
            endpoint: L10n.string("设备工具"),
            query: [
                URLQueryItem(name: "status", value: "waiting"),
                URLQueryItem(name: "installation", value: device),
                URLQueryItem(name: "grants", value: grants.joined(separator: ","))
            ])
        return raw.requests
    }

    func sendDeviceLease(
        config: ServerConfig, request: DeviceLeaseRequest,
        token: String, result: [String: JSONValue]? = nil
    ) async throws -> DeviceLeaseRequest {
        var body: [String: JSONValue] = [
            "installation": .string(request.installation), "claim_id": .string(token)
        ]
        if let result { body["result"] = .object(result) }
        let action = result == nil ? "claim" : "result"
        return try await sendJSONDecoding(
            config: config,
            path: "/api/plugins/oneday/device/requests/\(request.requestID)/\(action)",
            method: "POST", endpoint: L10n.string("设备工具"), body: body)
    }
}

@MainActor
final class DeviceLeasePoller {
    private var task: Task<Void, Never>?
    private weak var appState: AppState?

    func start(appState: AppState) {
        self.appState = appState
        appState.deviceSession.refreshPermissions()
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.tick() else { return }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func active(_ app: AppState, generation: UUID, device: String) -> Bool {
        !Task.isCancelled && app.phase == .connected && app.config != nil && !app.isDemo
            && app.accountGeneration == generation && DevicePreferences.deviceID == device
            && UIApplication.shared.applicationState == .active
    }

    private func tick() async -> Int {
        guard let app = appState, !app.isDemo, app.config != nil else { return 5 }
        let generation = app.accountGeneration
        let device = DevicePreferences.deviceID
        guard active(app, generation: generation, device: device) else { return 5 }
        let grants = DeviceGrant.current
        do {
            let waiting: [DeviceLeaseRequest] = try await app.performAdmin { client, config in
                guard let hermes = client as? HermesClient else { throw CancellationError() }
                return try await hermes.deviceLeaseRequests(
                    config: config, device: device, grants: grants)
            }
            for request in waiting where request.canClaim(on: device) {
                guard active(app, generation: generation, device: device) else { return 2 }
                await handle(request, app: app, generation: generation)
            }
            return waiting.isEmpty ? 5 : 1
        } catch HermesError.unexpectedStatus(_, 404), HermesError.serverError(_, 404, _) {
            return 60
        } catch {
            return 10
        }
    }

    private func handle(_ request: DeviceLeaseRequest, app: AppState, generation: UUID) async {
        let token = UUID().uuidString.lowercased()
        let claimed: DeviceLeaseRequest
        do {
            claimed = try await app.performAdmin { client, config in
                guard let hermes = client as? HermesClient else { throw CancellationError() }
                return try await hermes.sendDeviceLease(config: config, request: request, token: token)
            }
        } catch { return }
        guard claimed.confirms(request, token: token),
              active(app, generation: generation, device: request.installation) else { return }

        let action = DeviceLeaseAction(tool: request.tool, params: request.params)
        let outcome: [String: JSONValue]
        if let action {
            outcome = await execute(action, requestID: request.requestID, app: app)
        } else {
            outcome = failure("invalid_arguments")
        }

        // 只重送回执，绝不重跑写操作。异步读期间改账号或撤权时不回传数据。
        for attempt in 0..<3 {
            guard active(app, generation: generation, device: request.installation),
                  claimed.expiresAt > Date().timeIntervalSince1970 else { return }
            let revoked = action.map { !DeviceGrant.current.contains($0.grant) } ?? false
            let payload = revoked ? failure("grant_required") : outcome
            do {
                let receipt: DeviceLeaseRequest = try await app.performAdmin { client, config in
                    guard let hermes = client as? HermesClient else { throw CancellationError() }
                    return try await hermes.sendDeviceLease(
                        config: config, request: request, token: token, result: payload)
                }
                guard receipt.status == "done", receipt.matches(request),
                      receipt.result == payload else { break }
                if let action {
                    app.deviceSession.recordLease(tool: action.name, errorCode: payload["error"]?.stringValue)
                }
                return
            } catch is CancellationError {
                return
            } catch {
                if attempt < 2 { try? await Task.sleep(for: .seconds(attempt + 1)) }
            }
        }
        if let action, active(app, generation: generation, device: request.installation) {
            app.deviceSession.recordLease(tool: action.name, errorCode: "receipt_unconfirmed")
        }
    }

    private func failure(_ code: String) -> [String: JSONValue] {
        ["ok": .bool(false), "error": .string(code), "retryable": .bool(false)]
    }

    private func execute(
        _ action: DeviceLeaseAction, requestID: String, app: AppState
    ) async -> [String: JSONValue] {
        let permissions = DevicePermissions.currentStates()
        let grants = DeviceGrant.available(permissions: permissions)
        guard grants.contains(action.grant) else { return failure("grant_required") }
        if action.name == "appearance_get" || action.name == "appearance_set" {
            return executeAppearance(action)
        }
        let call = DeviceIncomingCall(
            callId: requestID, tool: action.name, arguments: action.arguments,
            createdAt: Date().timeIntervalSince1970, kind: nil)
        let outcome = await app.deviceSession.dispatcher.execute(
            call: call, permissions: permissions,
            agentCallEnabled: Dictionary(uniqueKeysWithValues: DeviceSourceID.allCases.map {
                ($0, grants.contains($0.rawValue))
            }))
        if let result = outcome.result {
            return ["ok": .bool(true), "result": result]
        }
        return failure(outcome.error?.code ?? "device_unreachable")
    }

    private func executeAppearance(_ action: DeviceLeaseAction) -> [String: JSONValue] {
        let key = AppearanceStorageKeys.appearanceMode
        if action.name == "appearance_set" {
            guard case .string(let mode)? = action.arguments["mode"],
                  AppearanceMode(rawValue: mode) != nil else { return failure("invalid_mode") }
            UserDefaults.standard.set(mode, forKey: key)
            guard UserDefaults.standard.string(forKey: key) == mode else { return failure("write_failed") }
        }
        let current = UserDefaults.standard.string(forKey: key) ?? AppearanceMode.system.rawValue
        return ["ok": .bool(true), "result": .object(["mode": .string(current)])]
    }
}

struct DeviceConnectCardView: View {
    @Environment(AppState.self) private var appState
    @State private var revision = 0

    private func binding(_ name: String) -> Binding<Bool> {
        Binding(get: {
            _ = revision
            if let source = DeviceSourceID(rawValue: name) {
                return appState.deviceSession.agentCallEnabled[source] == true
            }
            return DevicePreferences.grantEnabled(name)
        }, set: { on in
            if let source = DeviceSourceID(rawValue: name) {
                let controller = appState.deviceSession
                controller.setAgentCallEnabled(source, on)
                if on && controller.permissions[source] == .notDetermined {
                    Task { await controller.requestAccess(for: source) }
                }
            } else {
                DevicePreferences.setGrant(name, on)
            }
            revision += 1
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Text("本机标识末尾 \(String(DevicePreferences.deviceID.suffix(8)))")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(DesignTokens.secondaryText)
            ForEach(DeviceGrant.tools, id: \.self) { tool in
                let enabled = binding(tool)
                Toggle(DeviceGrant.label(tool), isOn: enabled)
                if enabled.wrappedValue {
                    if let source = DeviceSourceID(rawValue: tool),
                       appState.deviceSession.permissions[source]?.isUsable != true {
                        Text("请先在上方的设备权限中允许访问。")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    } else if DeviceGrant.writes.contains(tool + "_write") {
                        Toggle(DeviceGrant.label(tool + "_write"), isOn: binding(tool + "_write"))
                            .font(.footnote)
                            .padding(.leading, OneDayMetrics.spacingSM)
                    }
                }
            }
            Text("仅对当前账号生效。开启后，天天可在聊天中读取对应数据。修改操作需单独开启，关闭读取会一并关闭修改。")
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }
}
