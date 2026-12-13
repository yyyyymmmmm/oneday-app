import Foundation
import OneDayCore

/// Dashboard 负责按平台和独立配置计算开关状态，修改后重新读取清单确认。
@MainActor
@Observable
final class ToolsetsStore {
    enum State {
        case idle
        case loading
        /// 已打开页面但还没连上服务器（未连接/无凭据）
        case unavailable(String)
        case failed(String)
        case ready
    }

    private(set) var state: State = .idle
    /// 最近一次服务端清单（真源镜像，只被回读结果覆写）
    private(set) var list: ToolsetsListResponse?
    @ObservationIgnored private var listRequest = UUID()
    @ObservationIgnored private var owner: UUID?
    /// 终端后端（列表页尾独立段；与清单分开成败——后端
    /// 读不到不拖垮工具集清单）
    private(set) var backends: TerminalBackends?
    private(set) var backendsUnread = false
    private(set) var togglingNames: Set<String> = []
    private(set) var selectingBackend = false
    /// 列表页提示（页首呈现）：失败与未确认用 problem
    /// 语气、良性结果用普通语气
    private(set) var note: String?
    private(set) var noteIsProblem = false
    private(set) var refreshError: String?

    // MARK: 详情（细调）

    /// 一个工具集的细调装载结果：面板与模型目录分开
    /// 成败（一面读不到不拖垮另一面）
    struct Detail: Equatable {
        var panel: ToolsetConfigPanel?
        var panelFailed = false
        var catalog: ToolsetModelCatalog?
        var catalogFailed = false
        var loading = false
    }

    private(set) var detailName: String?
    private(set) var detail = Detail()
    private(set) var detailBusy = false
    private(set) var detailNote: String?
    private(set) var detailNoteIsProblem = false

    // MARK: - 读

    func load(appState: AppState) async {
        let generation = appState.accountGeneration
        if owner != generation || appState.config == nil {
            owner = generation
            list = nil
            backends = nil
            backendsUnread = false
            refreshError = nil
            note = nil
            detailName = nil
            detail = Detail()
        }
        guard appState.config != nil else {
            listRequest = UUID()
            state = .unavailable("连接服务器后即可查看工具集。")
            return
        }
        if list == nil { state = .loading }
        do {
            guard try await refreshList(appState: appState) != nil else { return }
        } catch {
            guard generation == appState.accountGeneration, !Task.isCancelled else { return }
            let failure = error as? HermesError
            let message = failure?.userMessage ?? "暂时无法读取工具集，请稍后再试。"
            if list != nil, failure?.isTransient ?? true {
                refreshError = message
            } else {
                list = nil
                refreshError = nil
                state = .failed(message)
            }
            return
        }
        guard generation == appState.accountGeneration else { return }
        await reloadBackends(appState: appState)
    }

    /// 刷新、重试和开关回读共用同一条请求路径，旧响应不能覆盖较新的清单。
    private func refreshList(appState: AppState) async throws -> ToolsetsListResponse? {
        let id = UUID()
        listRequest = id
        let generation = appState.accountGeneration
        let response: ToolsetsListResponse
        do {
            response = try await appState.performAdmin { client, config in
                try await client.toolsets(config: config)
            }
        } catch {
            guard listRequest == id, generation == appState.accountGeneration else { return nil }
            throw error
        }
        guard listRequest == id, generation == appState.accountGeneration, !Task.isCancelled else { return nil }
        list = response
        state = .ready
        refreshError = nil
        return response
    }

    private func reloadBackends(appState: AppState) async {
        guard appState.config != nil else { return }
        do {
            backends = try await appState.performAdmin { client, config in
                try await client.terminalBackends(config: config)
            }
            backendsUnread = false
        } catch {
            backendsUnread = true
        }
    }

    // MARK: - 启停

    func toggle(
        _ row: ToolsetRow, to target: Bool, appState: AppState
    ) async {
        let generation = appState.accountGeneration
        guard !togglingNames.contains(row.name), owner == generation,
              list?.row(named: row.name) == row else { return }
        guard appState.config != nil else {
            note = "还没连上服务器，暂时改不了。"
            noteIsProblem = true
            return
        }
        togglingNames.insert(row.name)
        defer { togglingNames.remove(row.name) }
        note = nil
        noteIsProblem = false
        let receipt: ToolsetToggleReceipt
        do {
            receipt = try await appState.performAdmin { client, config in
                try await client.setToolsetEnabled(
                    config: config, name: row.name, enabled: target
                )
            }
        } catch {
            guard generation == appState.accountGeneration, !Task.isCancelled else { return }
            let directive: ToolsetToggleDirective
            switch error as? HermesError {
            case .serverError(_, let status, _), .unexpectedStatus(_, let status):
                directive = .directive(status: status)
            case .sessionExpired, .loginRejected:
                directive = .unauthorized
            default:
                directive = .failed
            }
            noteIsProblem = true
            switch directive {
            case .unknownToolset:
                let refreshed = try? await refreshList(appState: appState)
                guard generation == appState.accountGeneration else { return }
                if let refreshed, refreshed.row(named: row.name) == nil {
                    note = "服务器已移除这个工具集，清单已更新。"
                    noteIsProblem = false
                } else {
                    note = "服务器未接受这次修改，请刷新后再试。"
                }
            case .unauthorized:
                note = "登录已失效，请重新登录后再试。"
            case .forbidden:
                note = "当前账号无权修改工具集。"
            case .invalidRequest:
                note = "服务器不支持这次修改，请检查服务器版本。"
            case .done, .failed:
                note = (error as? HermesError)?.userMessage ?? "修改失败，请稍后再试。"
            }
            return
        }
        guard generation == appState.accountGeneration, !Task.isCancelled else { return }
        let refreshed = try? await refreshList(appState: appState)
        guard generation == appState.accountGeneration, !Task.isCancelled else { return }
        guard let refreshed else {
            note = "已发送修改请求，暂时无法确认结果，请下拉刷新。"
            noteIsProblem = true
            return
        }
        guard receipt.ok, receipt.name == row.name, receipt.enabled == target,
              receipt.platform == nil || row.platform == nil || receipt.platform == row.platform,
              ToolsetReadback.isToggleConfirmed(name: row.name, target: target, in: refreshed) else {
            note = "服务器未确认这次修改，已显示最新状态。"
            noteIsProblem = true
            return
        }
    }

    // MARK: - 终端后端

    /// 选终端后端：写后回读 active 对上才算生效
    func selectBackend(
        _ backend: TerminalBackend, appState: AppState
    ) async {
        guard !selectingBackend else { return }
        guard backend.status.isSelectable else {
            note = "「\(backend.displayLabel)」还没就绪，暂时选不了。"
            noteIsProblem = true
            return
        }
        guard appState.config != nil else {
            note = "还没连上服务器，暂时改不了。"
            noteIsProblem = true
            return
        }
        selectingBackend = true
        defer { selectingBackend = false }
        note = nil
        do {
            try await appState.performAdmin { client, config in
                try await client.selectTerminalBackend(
                    config: config, backend: backend.name
                )
            }
        } catch let error as HermesError {
            note = "终端后端没切换成功：\(error.userMessage)"
            noteIsProblem = true
            return
        } catch {
            note = "终端后端没切换成功，请稍后再试。"
            noteIsProblem = true
            return
        }
        await reloadBackends(appState: appState)
        if let refreshed = backends,
           ToolsetReadback.isBackendConfirmed(
               refreshed, name: backend.name
           ) {
            note = nil
        } else {
            note = "切换请求已受理，但回读的当前后端还没变——下拉刷新再确认。"
            noteIsProblem = true
        }
    }

    // MARK: - 详情细调

    /// 进详情时装载细调两面（面板/目录分开成败）
    func loadDetail(name: String, appState: AppState) async {
        detailName = name
        detail = Detail(loading: true)
        detailNote = nil
        guard appState.config != nil else {
            detail = Detail(panelFailed: true, catalogFailed: true)
            return
        }
        var next = Detail()
        do {
            next.panel = try await appState.performAdmin { client, config in
                try await client.toolsetConfig(
                    config: config, name: name
                )
            }
        } catch {
            next.panelFailed = true
        }
        do {
            next.catalog = try await appState.performAdmin { client, config in
                try await client.toolsetModels(
                    config: config, name: name
                )
            }
        } catch {
            next.catalogFailed = true
        }
        // 详情页可能已切到别的集，迟到的回包不覆写
        guard detailName == name else { return }
        detail = next
    }

    /// 选 provider：写后回读面板 active_provider 对上
    /// 才算生效
    func selectProvider(
        _ provider: ToolsetProvider, appState: AppState
    ) async {
        guard let name = detailName, !detailBusy else { return }
        guard appState.config != nil else {
            detailNote = "还没连上服务器，暂时改不了。"
            detailNoteIsProblem = true
            return
        }
        detailBusy = true
        defer { detailBusy = false }
        detailNote = nil
        do {
            try await appState.performAdmin { client, config in
                try await client.selectToolsetProvider(
                    config: config, name: name, provider: provider.name
                )
            }
        } catch let error as HermesError {
            detailNote = "服务商没切换成功：\(error.userMessage)"
            detailNoteIsProblem = true
            return
        } catch {
            detailNote = "服务商没切换成功，请稍后再试。"
            detailNoteIsProblem = true
            return
        }
        do {
            let panel = try await appState.performAdmin { client, config in
                try await client.toolsetConfig(
                    config: config, name: name
                )
            }
            detail.panel = panel
            detail.panelFailed = false
            if ToolsetReadback.isProviderConfirmed(
                panel, provider: provider.name
            ) {
                detailNote = nil
            } else {
                detailNote = "切换请求已受理，但回读的当前服务商还没变——退出重进再确认。"
                detailNoteIsProblem = true
            }
        } catch {
            detailNote = "切换请求已发，但最新状态没读回来——退出重进再确认。"
            detailNoteIsProblem = true
        }
    }

    /// 选后端模型：写后回读目录 current 对上才算生效
    func selectModel(
        _ model: ToolsetModelOption, appState: AppState
    ) async {
        guard let name = detailName, !detailBusy else { return }
        guard appState.config != nil else {
            detailNote = "还没连上服务器，暂时改不了。"
            detailNoteIsProblem = true
            return
        }
        detailBusy = true
        defer { detailBusy = false }
        detailNote = nil
        do {
            try await appState.performAdmin { client, config in
                try await client.selectToolsetModel(
                    config: config, name: name, model: model.id
                )
            }
        } catch let error as HermesError {
            detailNote = "模型没切换成功：\(error.userMessage)"
            detailNoteIsProblem = true
            return
        } catch {
            detailNote = "模型没切换成功，请稍后再试。"
            detailNoteIsProblem = true
            return
        }
        do {
            let catalog = try await appState.performAdmin { client, config in
                try await client.toolsetModels(
                    config: config, name: name
                )
            }
            detail.catalog = catalog
            detail.catalogFailed = false
            if ToolsetReadback.isModelConfirmed(
                catalog, model: model.id
            ) {
                detailNote = nil
            } else {
                detailNote = "切换请求已受理，但回读的当前模型还没变——退出重进再确认。"
                detailNoteIsProblem = true
            }
        } catch {
            detailNote = "切换请求已发，但最新状态没读回来——退出重进再确认。"
            detailNoteIsProblem = true
        }
    }
}
