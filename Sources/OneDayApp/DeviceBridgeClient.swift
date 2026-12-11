import Foundation
import OneDayCore

/// 纯原生 Hermes 模式下设备桥已退役（不再依赖旧伴生层 /api/device-bridge）。
/// 保留类型与方法签名供 DeviceStore 零侵入编译，全部静默降级、零 404 请求。设备同步副本面（sync*）已整删：数据现读现回。
enum DeviceBridgeError: Error, Sendable, Equatable {
    case noKey
    case unauthorized
    case unknownSession
    case failed(String)
}

struct DeviceSessionGrant: Decodable, Sendable {
    let sessionId: String
    let pollWaitSec: Double
    let callTimeoutSec: Double
    let sessionTtlSec: Double
}

struct DeviceIncomingCall: Decodable, Sendable {
    let callId: String
    let tool: String
    let arguments: [String: JSONValue]
    let createdAt: Double
    let kind: String?
}

final class DeviceBridgeClient: @unchecked Sendable {
    private static let unsupportedMessage = "纯原生 Hermes 模式下已停用旧版设备反向轮询桥。"

    func registerSession(
        config: ServerConfig, deviceId: String, appVersion: String,
        permissions: [String: String], tools: [String],
        agentCall: [String: Bool] = [:],
        capabilities: [String] = []
    ) async throws -> DeviceSessionGrant {
        throw DeviceBridgeError.failed(Self.unsupportedMessage)
    }

    func heartbeat(
        config: ServerConfig, sessionId: String
    ) async throws -> Bool {
        false
    }

    func poll(
        config: ServerConfig, sessionId: String, wait: Double
    ) async throws -> DeviceIncomingCall? {
        nil
    }

    func respond(
        config: ServerConfig, sessionId: String, callId: String,
        result: JSONValue?, error: DeviceToolError?,
        errorFields: [String: JSONValue] = [:]
    ) async throws {}

    func resumeCall(
        config: ServerConfig, resumeToken: String
    ) async throws -> PermissionResumeOutcome {
        PermissionResumeOutcome.from(httpStatus: 404, body: nil)
    }

    func parkState(
        config: ServerConfig, resumeToken: String
    ) async throws -> PermissionParkState? {
        nil
    }

    func disconnect(config: ServerConfig, sessionId: String) async {}

}
