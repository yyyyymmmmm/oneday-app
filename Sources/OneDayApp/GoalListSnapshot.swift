import Foundation
import OneDayCore

/// 目标列表派生快照（第 3 项，照抄 FeedList-
/// Snapshot 模式）：GoalBoard.grouped 一次算齐、
/// body 重跑（展开/折叠/sheet/轮询无变化等）
/// 直接复用，不再每帧重排全表。
struct GoalListSnapshot: Equatable {
    let active: [BridgeGoal]
    let completed: [BridgeGoal]

    static func make(goals: [BridgeGoal]) -> GoalListSnapshot {
        let grouped = GoalBoard.grouped(goals)
        return GoalListSnapshot(
            active: grouped.active,
            completed: grouped.completed
        )
    }
}

/// 目标派生快照缓存：按目标数组指纹缓存，输入未
/// 变直接复用。
final class GoalSnapshotCache {
    private var lastGoals: [BridgeGoal]?
    private var lastSnapshot: GoalListSnapshot?

    private(set) var revision = 0

    func snapshot(goals: [BridgeGoal]) -> GoalListSnapshot {
        if let lastSnapshot, lastGoals == goals {
            return lastSnapshot
        }
        let made = GoalListSnapshot.make(goals: goals)
        lastGoals = goals
        lastSnapshot = made
        revision += 1
        return made
    }
}

/// One document per folder or goal placement. Task execution stays on the board.
struct GoalPlacement: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var parent: String?
    var position: Double
    var folderName: String?
    var category: GoalCategory?
    var categoryIsExplicit: Bool = false
    var isAssistantTask: Bool = false
    var isTask: Bool = false

    init(id: String, parent: String? = nil, position: Double = 0,
         folderName: String? = nil, category: GoalCategory? = nil,
         categoryIsExplicit: Bool = false, isAssistantTask: Bool = false, isTask: Bool = false) {
        self.id = id
        self.parent = parent
        self.position = position
        self.folderName = folderName
        self.category = category
        self.categoryIsExplicit = categoryIsExplicit
        self.isAssistantTask = isAssistantTask
        self.isTask = isTask
    }

    private enum CodingKeys: String, CodingKey {
        case id, parent, position, folderName, category, categoryIsExplicit, isAssistantTask, isTask
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        parent = try values.decodeIfPresent(String.self, forKey: .parent)
        position = try values.decodeIfPresent(Double.self, forKey: .position) ?? 0
        folderName = try values.decodeIfPresent(String.self, forKey: .folderName)
        category = try values.decodeIfPresent(GoalCategory.self, forKey: .category)
        categoryIsExplicit = try values.decodeIfPresent(Bool.self, forKey: .categoryIsExplicit) ?? (category != nil)
        isAssistantTask = try values.decodeIfPresent(Bool.self, forKey: .isAssistantTask) ?? false
        isTask = try values.decodeIfPresent(Bool.self, forKey: .isTask) ?? false
    }

    static func fileKey(_ id: String) -> String {
        Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }
}

@Observable @MainActor
final class GoalOrganizer {
    private(set) var records: [String: GoalPlacement] = [:]
    private(set) var ready = false
    private(set) var busy = false
    var error: String?
    private var request = UUID()
    private var folder: String?
    private var scope: ServerConfig?
    private var scopeBoard: String?
    private var loadGeneration = UUID()
    /// 同配置同看板的在飞加载（多入口并发触发时合
    /// 并等同一轮，不互相作废对方的落位）
    private var loadTask: Task<Void, Never>?
    private var loadTaskKey: String?

    func reset() {
        resetContents()
        loadTask = nil
        loadTaskKey = nil
    }

    private func resetContents() {
        request = UUID()
        loadGeneration = UUID()
        records = [:]
        ready = false
        busy = false
        folder = nil
        scope = nil
        scopeBoard = nil
        error = nil
    }

    func load(app: AppState, board: String) async {
        guard let config = app.config else { reset(); return }
        let key = config.baseString + "|" + board
        if let loadTask, loadTaskKey == key {
            await loadTask.value
            return
        }
        let task = Task {
            await self.performLoad(
                app: app, board: board, config: config
            )
        }
        loadTask = task
        loadTaskKey = key
        await task.value
        if loadTaskKey == key {
            loadTask = nil
            loadTaskKey = nil
        }
    }

    private func performLoad(
        app: AppState, board: String, config: ServerConfig
    ) async {
        if scope != config || scopeBoard != board {
            resetContents()
        }
        if busy {
            busy = false
            request = UUID()
        }
        scope = config
        scopeBoard = board
        let token = UUID()
        request = token
        loadGeneration = token
        busy = true
        defer { if request == token { busy = false } }
        do {
            let (path, rows) = try await app.performAdmin { client, cfg in
                let root = try await HermesWorkspaceRoot.resolve(using: client, config: cfg, requireVerifiedRoot: true)
                let path = (root.isEmpty ? "" : root + "/") + "oneday-list-" + GoalPlacement.fileKey(board)
                let listing: FilesListing
                do { listing = try await client.files(config: cfg, path: path) }
                catch HermesError.unexpectedStatus(_, 404) { return (path, [GoalPlacement]()) }
                var rows: [GoalPlacement] = []
                for file in listing.entries where !file.isDirectory && file.name.hasSuffix(".json") {
                    let data = try await client.fileData(config: cfg, path: file.path)
                    let row = try JSONDecoder().decode(GoalPlacement.self, from: data)
                    if file.name == GoalPlacement.fileKey(row.id) + ".json" { rows.append(row) }
                }
                return (path, rows)
            }
            guard request == token, loadGeneration == token, app.config == config else { return }
            records = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            folder = path
            ready = true
            error = nil
        } catch {
            if request == token { ready = false; self.error = (error as? HermesError)?.userMessage ?? "清单布局读取失败，请刷新。" }
        }
    }

    func record(_ row: GoalPlacement) {
        records[row.id] = row
    }

    func canMove(_ id: String, into parent: String?) -> Bool {
        var next = parent
        var visited: Set<String> = [id]
        while let current = next {
            guard visited.insert(current).inserted else { return false }
            next = records[current]?.parent
        }
        return true
    }

    @discardableResult
    func save(_ row: GoalPlacement, app: AppState, board: String) async -> Bool {
        // 保存失败一律明示：前置条件不满足也落人话
        // 错误，不再静默回 false 让调用方无话可说。
        // 唯看板/配置已切换的过期调用不污染新面
        guard scope == app.config, scopeBoard == board else {
            return false
        }
        guard ready, let folder else {
            error = "清单布局尚未同步，请刷新后重试。"
            return false
        }
        guard !busy else {
            error = "清单布局正在同步，请稍后再试。"
            return false
        }
        guard canMove(row.id, into: row.parent) else {
            error = "不能把事项移动到它自己的下级里。"
            return false
        }
        guard row.position.isFinite else {
            error = "布局保存失败，请刷新核对。"
            return false
        }
        let token = request
        busy = true
        defer { if request == token { busy = false } }
        do {
            try await app.performAdmin { client, cfg in
                let path = folder + "/" + GoalPlacement.fileKey(row.id) + ".json"
                let bytes = try JSONEncoder().encode(row)
                let dataURL = "data:application/json;base64," + bytes.base64EncodedString()
                do { try await client.makeDirectory(config: cfg, path: folder) }
                catch { _ = try await client.files(config: cfg, path: folder) }
                try await client.uploadFile(config: cfg, path: path, dataURL: dataURL, overwrite: true)
                let saved = try await client.fileData(config: cfg, path: path)
                guard try JSONDecoder().decode(GoalPlacement.self, from: saved) == row else {
                    throw OneDayBridgeError.failed("这项清单布局已被其他设备修改，请刷新核对。")
                }
            }
            guard request == token, loadGeneration == token else {
                // 同板重载作废了本轮落位：如实明示，
                // 不假装保存成功；已切板则不污染新面
                if scopeBoard == board {
                    error = "清单布局刚刷新过，这次保存没有确认，请核对后重试。"
                }
                return false
            }
            records[row.id] = row
            error = nil
            return true
        } catch {
            if request == token {
                self.error = (error as? OneDayBridgeError).map(GoalsStore.message(for:))
                    ?? (error as? HermesError)?.userMessage ?? "布局保存失败，请刷新核对。"
            }
            return false
        }
    }
}
