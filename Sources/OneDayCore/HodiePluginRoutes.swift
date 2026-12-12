import Foundation

/// Dashboard API supplied by the Hodie plugin. The wire name remains stable
/// across app releases. Keep in sync with Scripts/verify-hodie-routes.py.
public struct HodiePluginRoutes: Sendable {
    public static let prefix = "/api/plugins/oneday"
    public let method: String
    public let path: String

    private init(_ method: String, _ suffix: String) {
        self.method = method
        self.path = Self.prefix + suffix
    }

    public static func contains(path: String) -> Bool {
        path == prefix || path.hasPrefix(prefix + "/")
    }

    // ServerConfig.endpoint constructs the URL and encodes its path once.
    // A dynamic ID is a single decoded segment, never an arbitrary URL fragment.
    private static func segment(_ id: String) throws -> String {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id != ".", id != "..", id.rangeOfCharacter(from: .controlCharacters) == nil,
              id.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?#%")) == nil else {
            throw HermesError.decodingFailed(endpoint: L10n.string("有天插件"))
        }
        return id
    }

    private static func catalogID(_ id: String) throws -> String {
        guard id.utf8.count == 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw HermesError.unexpectedStatus(endpoint: L10n.string("资源库"), status: 404)
        }
        return id
    }

    public static let status = Self("GET", "/status")
    public static let context = Self("GET", "/context")
    public static let notifications = Self("GET", "/notifications")
    public static let notificationReceipts = Self("POST", "/notifications/receipts")
    public static let analyticsUsage = Self("GET", "/analytics/usage")
    public static let analyticsModels = Self("GET", "/analytics/models")
    public static let avatar = Self("GET", "/identity/avatar")
    public static let saveAvatar = Self("PUT", "/identity/avatar")

    public static let storeSSHKey = Self("POST", "/computers/ssh-key")
    public static let saveSSHTarget = Self("POST", "/computers/ssh-target")
    public static func sshKey(_ id: String) throws -> Self {
        Self("GET", "/computers/ssh-key/\(try segment(id))")
    }
    public static func deleteSSHKey(_ id: String) throws -> Self {
        Self("DELETE", "/computers/ssh-key/\(try segment(id))")
    }

    public static let fileDownload = Self("GET", "/files/download")
    public static let fileCatalog = Self("GET", "/files/catalog")
    public static func fileTicket(_ fileID: String) throws -> Self {
        Self("POST", "/files/catalog/\(try catalogID(fileID))/ticket")
    }
    public static func hideFile(_ fileID: String) throws -> Self {
        Self("DELETE", "/files/catalog/\(try catalogID(fileID))")
    }

    public static func registerPush(_ installation: UUID) -> Self {
        Self("PUT", "/push/devices/\(installation.uuidString)")
    }
    public static func removePush(_ installation: UUID) -> Self {
        Self("DELETE", "/push/devices/\(installation.uuidString)")
    }

    public static let feedStatus = Self("GET", "/feed/status")
    public static let feedUnits = Self("GET", "/feed/units")
    public static let feedBrief = Self("GET", "/feed/brief")
    public static let saveFeedBrief = Self("PUT", "/feed/brief")
    public static let regenerateFeed = Self("POST", "/feed/regenerate")
    public static func feedUnit(_ uid: Int) -> Self {
        Self("GET", "/feed/units/\(uid)")
    }
    public static func markFeedSeen(_ uid: Int) -> Self {
        Self("POST", "/feed/units/\(uid)/seen")
    }
    public static func loveFeedUnit(_ uid: Int) -> Self {
        Self("POST", "/feed/units/\(uid)/love")
    }
    public static func deleteFeedUnit(_ uid: Int) -> Self {
        Self("DELETE", "/feed/units/\(uid)")
    }
    public static func discussFeedUnit(_ uid: Int) -> Self {
        Self("POST", "/feed/units/\(uid)/discuss")
    }

    public static let ideas = Self("GET", "/ideas")
    public static let createIdea = Self("POST", "/ideas")
    public static func editIdea(_ iid: Int) -> Self {
        Self("PATCH", "/ideas/\(iid)")
    }
    public static func deleteIdea(_ iid: Int) -> Self {
        Self("DELETE", "/ideas/\(iid)")
    }
    public static func runIdea(_ iid: Int) -> Self {
        Self("POST", "/ideas/\(iid)/run")
    }

    public static let activityRuns = Self("GET", "/activity/runs")
    public static func activityRun(_ runID: String) throws -> Self {
        Self("GET", "/activity/runs/\(try segment(runID))")
    }
    public static let memories = Self("GET", "/memory")
    public static let saveMemory = Self("POST", "/memory")
    public static func deleteMemory(_ entryID: String) throws -> Self {
        Self("DELETE", "/memory/\(try segment(entryID))")
    }

    public static let deviceRequests = Self("GET", "/device/requests")
    public static func claimDeviceRequest(_ requestID: String) throws -> Self {
        Self("POST", "/device/requests/\(try segment(requestID))/claim")
    }
    public static func deviceResult(_ requestID: String) throws -> Self {
        Self("POST", "/device/requests/\(try segment(requestID))/result")
    }
}
