import Foundation
import OneDayCore

/// 服务器作用域依赖容器（大厂 SessionScope 模式）：
/// - 将所有绑定当前服务器配置的共享 Store 从 `AppState` 散落字段统一收口到同一生命周期容器；
/// - 断开连接或切换服务器时通过 `AppState.resetSessionScope()` 整包销毁重建，
///   彻底杜绝跨服务器状态残留与隐式单例污染。
@MainActor
final class SessionScope {
    private unowned let appState: AppState
    private let isDemo: Bool
    let usageSnapshots = UsageSnapshots()
    lazy var feedStore = FeedStore()
    private var modelSettings: (generation: UUID, store: ModelManagementStore)?

    var modelSettingsStore: ModelManagementStore {
        let generation = appState.accountGeneration
        if let modelSettings, modelSettings.generation == generation { return modelSettings.store }
        let store = ModelManagementStore()
        modelSettings = (generation, store)
        return store
    }

    private var _hubStore: AgentHubStore?
    private var _cronStore: CronStore?
    private var _ledgerStore: LedgerStore?
    private var _ledgerGeneration: UUID?
    private var _kanbanStore: KanbanStore?
    private var _monitorsStore: (generation: UUID, config: ServerConfig?, store: MonitorsStore)?
    private var _ideasStore: IdeasStore?
    private var _goalsStore: GoalsStore?
    private var _libraryListStore: LibraryListStore?

    init(appState: AppState, isDemo: Bool) {
        self.appState = appState
        self.isDemo = isDemo
    }

    func hubStore() -> AgentHubStore {
        if let existing = _hubStore { return existing }
        let store = AgentHubStore(
            appState: appState,
            gateClient: isDemo ? DemoWriteGateClient() : nil
        )
        _hubStore = store
        return store
    }

    /// 已建则返回，未建不懒建（身份刷新同步用，避免
    /// 冷路径仅为同步名而拉起整份枢纽店）
    func hubStoreIfLoaded() -> AgentHubStore? { _hubStore }

    func cronStore() -> CronStore {
        if let existing = _cronStore, existing.belongsToCurrentAccount { return existing }
        let store = CronStore(appState: appState)
        _cronStore = store
        return store
    }

    func ledgerStore() -> LedgerStore {
        let generation = appState.accountGeneration
        if let existing = _ledgerStore, _ledgerGeneration == generation { return existing }
        let store = LedgerStore(accountID: appState.chatAccountID, runLedger: appState.runLedger, archiveEnabled: !isDemo, nativePreferred: !isDemo)
        _ledgerStore = store
        _ledgerGeneration = generation
        return store
    }

    func kanbanStore() -> KanbanStore {
        if let existing = _kanbanStore { return existing }
        let store = KanbanStore()
        _kanbanStore = store
        return store
    }

    func monitorsStore() -> MonitorsStore {
        if let existing = _monitorsStore, existing.generation == appState.accountGeneration,
           existing.config == appState.config { return existing.store }
        let store = MonitorsStore()
        _monitorsStore = (appState.accountGeneration, appState.config, store)
        return store
    }

    func ideasStore() -> IdeasStore {
        if let existing = _ideasStore { return existing }
        let store = IdeasStore(client: NativeFeedIdeasClient())
        _ideasStore = store
        return store
    }

    func goalsStore() -> GoalsStore {
        if let existing = _goalsStore { return existing }
        let store = GoalsStore()
        _goalsStore = store
        return store
    }

    func libraryListStore() -> LibraryListStore {
        if let existing = _libraryListStore { return existing }
        let store = LibraryListStore()
        _libraryListStore = store
        return store
    }
}
