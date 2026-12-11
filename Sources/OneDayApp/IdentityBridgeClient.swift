import CryptoKit
import Foundation
import OneDayCore

/// 身份与头像同步错误。
enum IdentityBridgeError: Error, Sendable, Equatable {
    case noKey
    case unauthorized
    case bridgeMissing
    case failed(String)
}

/// 头像仓状态（跨 iPhone / Mac 同步，持久化于 Hermes 原生工作区 `oneday/avatar_state.json`）
struct IdentityAvatarState: Codable, Sendable {
    struct Item: Codable, Sendable {
        let id: String
        let kind: String
        let presetId: String?
        let contentType: String?
        let bytes: Int?
        let sha256: String?
        var current: Bool
        let createdAt: Double?
        let source: String?

        var createdAtDate: Date? {
            createdAt.map { Date(timeIntervalSince1970: $0) }
        }
    }

    var currentId: String?
    var items: [Item]
    var currentUpdatedAt: Double?
    var currentSource: String?
    var assetDirectory: String? = nil

    var currentItem: Item? {
        items.first(where: { $0.id == currentId })
            ?? items.first(where: { $0.current })
    }

    mutating func select(_ item: Item) {
        var selected = item
        selected.current = true
        var seen = Set([item.id])
        let history = items.filter { seen.insert($0.id).inserted }.prefix(19)
        items = [selected] + history.map { previous in
            var inactive = previous
            inactive.current = false
            return inactive
        }
        currentId = item.id
        currentUpdatedAt = item.createdAt
        currentSource = item.source
    }

    var currentUpdatedAtDate: Date? {
        if let currentUpdatedAt {
            return Date(timeIntervalSince1970: currentUpdatedAt)
        }
        return currentItem?.createdAtDate
    }
}

/// 新版实例管理头像选择和历史。图片继续使用 Hermes 原有文件服务。
final class IdentityBridgeClient: @unchecked Sendable {
    private let hermes: HermesClient

    private static let avatarPath = "/api/plugins/oneday/identity/avatar"
    private static let stateRelativePath = "oneday/avatar_state.json"
    private static let avatarDirRelativePath = "oneday/avatars"

    init(hermes: HermesClient = HermesClient()) {
        self.hermes = hermes
    }

    private func workspaceRoot(config: ServerConfig) async throws -> String {
        do {
            return try await HermesWorkspaceRoot.resolve(using: hermes, config: config, requireVerifiedRoot: true)
        } catch let err as HermesError {
            throw mapError(err)
        } catch {
            throw IdentityBridgeError.failed(error.localizedDescription)
        }
    }

    private func fullPath(root: String, relative: String) -> String {
        let clean = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return root.isEmpty ? clean : "\(root)/\(clean)"
    }

    private func mapError(_ error: HermesError) -> IdentityBridgeError {
        switch error {
        case .apiKeyRejected, .sessionExpired:
            return .unauthorized
        default:
            return .failed(error.userMessage)
        }
    }

    func avatarState(config: ServerConfig) async throws -> IdentityAvatarState {
        if let state = try await managedState(config: config) { return state }
        return try await legacyState(config: config)
    }

    private func managedState(config: ServerConfig) async throws -> IdentityAvatarState? {
        do {
            return try await hermes.getJSON(config: config, path: Self.avatarPath, endpoint: "头像与历史")
        } catch HermesError.unexpectedStatus(_, 404) {
            return nil
        }
    }

    private func select(config: ServerConfig, body: [String: JSONValue]) async throws -> IdentityAvatarState {
        try await hermes.sendJSONDecoding(config: config, path: Self.avatarPath, method: "PUT", endpoint: "选择头像", body: body)
    }

    private func legacyState(config: ServerConfig) async throws -> IdentityAvatarState {
        let root = try await workspaceRoot(config: config)
        let path = fullPath(root: root, relative: Self.stateRelativePath)
        let data = try await hermes.fileData(config: config, path: path, revalidate: true)
        return try JSONDecoder().decode(IdentityAvatarState.self, from: data)
    }

    private func legacyStateForWriting(config: ServerConfig) async throws -> IdentityAvatarState {
        do {
            return try await legacyState(config: config)
        } catch HermesError.unexpectedStatus(_, 404) {
            return IdentityAvatarState(currentId: nil, items: [], currentUpdatedAt: nil, currentSource: nil)
        }
    }

    func avatarImage(config: ServerConfig, id: String, assetDirectory: String?) async throws -> Data {
        guard id.range(of: #"^[A-Za-z0-9_-]{1,160}$"#, options: .regularExpression) != nil else {
            throw IdentityBridgeError.failed("头像文件标识无效。")
        }
        let directory: String
        if let assetDirectory { directory = assetDirectory }
        else { directory = fullPath(root: try await workspaceRoot(config: config), relative: Self.avatarDirRelativePath) }
        let path = fullPath(root: directory, relative: "\(id).jpg")
        do {
            return try await hermes.fileData(config: config, path: path, revalidate: true)
        } catch let err as HermesError {
            throw mapError(err)
        } catch {
            throw IdentityBridgeError.failed(error.localizedDescription)
        }
    }

    func addAvatarPreset(
        config: ServerConfig, presetID: String
    ) async throws -> IdentityAvatarState {
        if let state = try await managedState(config: config) {
            if state.currentItem?.presetId == presetID { return state }
            return try await select(config: config, body: ["kind": .string("preset"), "preset_id": .string(presetID)])
        }
        var state = try await legacyStateForWriting(config: config)
        if let current = state.currentItem, current.kind == "preset", current.presetId == presetID {
            return state
        }
        let now = Date().timeIntervalSince1970
        let newID = "preset-\(presetID)-\(Int(now * 1000))"
        let item = IdentityAvatarState.Item(
            id: newID,
            kind: "preset",
            presetId: presetID,
            contentType: nil,
            bytes: nil,
            sha256: nil,
            current: true,
            createdAt: now,
            source: "app-user"
        )
        state.select(item)
        try await saveState(config: config, state: state)
        return state
    }

    func addAvatarImage(
        config: ServerConfig, imageData: Data
    ) async throws -> IdentityAvatarState {
        let state = try await managedState(config: config)
        let digest = SHA256.hash(data: imageData)
        let shaHex = digest.compactMap { String(format: "%02x", $0) }.joined()
        let newID: String
        let directory: String
        if let state {
            if state.currentItem?.sha256 == shaHex { return state }
            newID = "img-\(shaHex)"
            // 插件状态可能没带 assetDirectory（预设
            // 先行建状态时）：回落工作区 oneday/
            // avatars，与 legacy 同目录，不许因此
            // 挡住换头像
            if let assetDirectory = state.assetDirectory {
                directory = assetDirectory
            } else {
                directory = fullPath(
                    root: try await workspaceRoot(config: config),
                    relative: Self.avatarDirRelativePath)
            }
        } else {
            newID = "img-\(shaHex.prefix(12))"
            directory = fullPath(root: try await workspaceRoot(config: config), relative: Self.avatarDirRelativePath)
        }
        let imgPath = fullPath(root: directory, relative: "\(newID).jpg")
        let dataURL = "data:image/jpeg;base64,\(imageData.base64EncodedString())"
        do {
            try await hermes.uploadFile(
                config: config, path: imgPath, dataURL: dataURL, overwrite: true
            )
        } catch let err as HermesError {
            throw mapError(err)
        }

        if state != nil {
            return try await select(config: config, body: ["kind": .string("image"), "sha256": .string(shaHex)])
        }
        return try await selectLegacyImage(config: config, newID: newID, shaHex: shaHex, bytes: imageData.count)
    }

    private func selectLegacyImage(
        config: ServerConfig, newID: String, shaHex: String, bytes: Int
    ) async throws -> IdentityAvatarState {
        var state = try await legacyStateForWriting(config: config)
        if let current = state.currentItem, current.id == newID, current.sha256 == shaHex {
            return state
        }
        let item = IdentityAvatarState.Item(
            id: newID,
            kind: "image",
            presetId: nil,
            contentType: "image/jpeg",
            bytes: bytes,
            sha256: shaHex,
            current: true,
            createdAt: Date().timeIntervalSince1970,
            source: "app-user"
        )
        state.select(item)
        try await saveState(config: config, state: state)
        return state
    }

    private func saveState(
        config: ServerConfig, state: IdentityAvatarState
    ) async throws {
        let root = try await workspaceRoot(config: config)
        let path = fullPath(root: root, relative: Self.stateRelativePath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        let dataURL = "data:application/json;base64,\(data.base64EncodedString())"
        do {
            try await hermes.uploadFile(
                config: config, path: path, dataURL: dataURL, overwrite: true
            )
        } catch let err as HermesError {
            throw mapError(err)
        }
    }
}
