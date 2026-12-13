import OneDayDesign
import OneDayCore
import SwiftUI

/// 服务商编辑（0.37.0 添加形态；§119 扩编辑既有）：
/// 表单四件套（名／址／钥／模型）＋测连接三态（连通
/// 报发现数／通但无目录教手填／失败给「仍然保存」出
/// 路）。编辑态名字锁定（名字是条目键）、密钥留空＝
/// 不改。密钥只在提交时经服务端通道保存，App 不留
/// 存（保存后字段随 sheet 关闭销毁，本地零持久化）。
struct ProviderEditorView: View {
    var store: ModelManagementStore
    /// 非 nil＝编辑这家既有服务商；nil＝添加新服务商
    var makeDefaultOnAdd: Bool
    var editing: ProviderRegistry.Entry?
    /// 保存成功回调（父页据此重拉）
    var onDone: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var name: String
    @State private var baseURL: String
    @State private var apiKey = ""
    /// 拉到的模型全集（勾选制）；手填的并入 selected
    @State private var fetchedModels: [String]
    @State private var selectedModels: [String]
    @State private var modelsExpanded = false
    @State private var manualModel = ""
    @State private var isProbing = false
    @State private var probeOutcome: ProviderConnectionOutcome?
    @State private var isSaving = false
    @State private var formProblem: String?

    init(
        store: ModelManagementStore,
        editing: ProviderRegistry.Entry? = nil,
        makeDefaultOnAdd: Bool = false,
        onDone: @escaping (Bool) -> Void
    ) {
        self.store = store
        self.makeDefaultOnAdd = makeDefaultOnAdd
        self.editing = editing
        self.onDone = onDone
        _name = State(initialValue: editing?.displayName ?? "")
        _baseURL = State(initialValue: editing?.baseURL ?? "")
        _fetchedModels = State(initialValue: editing?.models ?? [])
        _selectedModels = State(initialValue: editing?.models ?? [])
    }

    private var isEditing: Bool { editing != nil }

    private var requiresNewKey: Bool {
        guard let editing, editing.keyEnv != nil, apiKey.isEmpty, let old = URLComponents(string: editing.baseURL ?? ""),
              let new = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return old.scheme?.lowercased() != new.scheme?.lowercased()
            || old.host?.lowercased() != new.host?.lowercased() || old.port != new.port
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字（如：某某直连）", text: $name)
                        .disabled(isEditing)
                        .settingsFieldLabel("名字")
                    TextField("接口地址（以 /v1 结尾）", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .settingsFieldLabel("接口地址")
                } header: {
                    Text("服务商")
                }
                Section {
                    SecureField(
                        L10n.string(isEditing ? "新密钥（留空表示不改）" : "API Key（可选）"),
                        text: $apiKey
                    )
                } header: {
                    Text("密钥")
                } footer: {
                    Text(L10n.string(isEditing
                        ? "名字是这家服务商的标识，不能改名；要换名字请删掉重新添加。密钥只在保存时发给你的服务端保存，App 不留存。"
                        : "密钥只在保存时发给你的服务端保存，App 不留存。"))
                }

                Section {
                    Button {
                        Task { await probe() }
                    } label: {
                        HStack {
                            Text("测连接并拉取模型列表")
                            Spacer()
                            if isProbing {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isSaving || isProbing || baseURL.isEmpty)
                    if let probeOutcome {
                        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                            Text(probeOutcome.headline())
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.primaryText)
                            if let advice = probeOutcome.advice() {
                                Text(advice)
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                    }
                    if !fetchedModels.isEmpty {
                        DisclosureGroup(isExpanded: $modelsExpanded) {
                            ForEach(fetchedModels, id: \.self) { model in
                                Button {
                                    Haptics.selection()
                                    toggle(model)
                                } label: {
                                    HStack {
                                        Text(model)
                                            .font(DesignTokens.codeCallout)
                                            .foregroundStyle(DesignTokens.primaryText)
                                        Spacer()
                                        if selectedModels.contains(model) {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(DesignTokens.accent)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.odPressable)
                                .accessibilityAddTraits(selectedModels.contains(model) ? .isSelected : [])
                            }
                        } label: {
                            Text(L10n.format(
                                "可选模型（已选 %@ / %@）",
                                selectedModels.count.formatted(.number.locale(AppLocale.uiLocale)),
                                fetchedModels.count.formatted(.number.locale(AppLocale.uiLocale))
                            ))
                        }
                    }
                    HStack {
                        TextField("手动填模型名", text: $manualModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("添加") { addManual() }
                            .disabled(manualModel.trimmingCharacters(
                                in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("模型")
                } footer: {
                    Text("保存时会自动获取模型。也可以先获取并勾选，或手动填写模型名。")
                }

                if let formProblem {
                    Section {
                        Text(formProblem)
                            .font(.callout)
                            .foregroundStyle(DesignTokens.danger)
                    }
                }
            }
            .disabled(isSaving || isProbing)
            .onChange(of: baseURL) { resetDiscovery() }
            .onChange(of: apiKey) { resetDiscovery() }
            .settingsFormLayout()
            .navigationTitle(L10n.string(isEditing ? "编辑服务商" : "添加服务商"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving || isProbing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string(isSaving ? "正在保存…" : "保存")) {
                        Task { await save() }
                    }
                    .disabled(isSaving || isProbing)
                }
            }
        }
        .interactiveDismissDisabled(isSaving || isProbing)
        .fullscreenPopBridge()
    }

    private func toggle(_ model: String) {
        if let index = selectedModels.firstIndex(of: model) {
            selectedModels.remove(at: index)
        } else {
            selectedModels.append(model)
        }
    }

    private func addManual() {
        let model = manualModel.trimmingCharacters(in: .whitespaces)
        guard !model.isEmpty else { return }
        if !fetchedModels.contains(model) { fetchedModels.append(model) }
        if !selectedModels.contains(model) {
            selectedModels.append(model)
        }
        manualModel = ""
    }

    private func resetDiscovery() {
        probeOutcome = nil
        formProblem = nil
        if baseURL != editing?.baseURL {
            fetchedModels = []
            selectedModels = []
        }
    }

    private func acceptCatalog(_ models: [String]) {
        let existing = Set(fetchedModels)
        selectedModels += models.filter { !existing.contains($0) }
        fetchedModels += models.filter { !existing.contains($0) }
    }

    /// 测连接：填了新密钥就用新密钥直连；编辑态没填
    /// 新密钥则用服务端已存的那把（经 reveal 只过手）
    private func probe() async {
        isProbing = true
        defer { isProbing = false }
        if isEditing, apiKey.isEmpty, let editing {
            guard !requiresNewKey else {
                probeOutcome = .failed(message: L10n.string("更换接口地址后，请填写该地址的密钥。"))
                return
            }
            var draft = editing
            draft.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = await store.fetchRefreshedModels(
                entry: draft, appState: appState
            )
            probeOutcome = result.outcome
            if let models = result.models {
                acceptCatalog(models)
            }
            return
        }
        do {
            let models = try await store.probeProviderModels(
                baseURL: baseURL, apiKey: apiKey, appState: appState
            )
            acceptCatalog(models)
            probeOutcome = .connected(modelCount: models.count)
        } catch let error as ProviderProbeClient.ProbeFailure {
            probeOutcome = error.connectionOutcome
        } catch HermesError.demoLimitReached {
            probeOutcome = .failed(message: HermesError.demoLimitReached.userMessage)
        } catch {
            probeOutcome = .failed(message: L10n.string("拉取没能完成，可以手动填模型名。"))
        }
    }

    private func save() async {
        guard !isSaving, !isProbing else { return }
        isSaving = true
        defer { isSaving = false }
        if requiresNewKey {
            formProblem = L10n.string("更换接口地址后，请填写该地址的密钥。")
            return
        }
        if !manualModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { addManual() }
        let problem = isEditing
            ? ProviderRegistry.validateEditDraft(baseURL: baseURL, apiKey: apiKey, models: selectedModels)
            : ProviderRegistry.validateDraft(name: name, baseURL: baseURL, apiKey: apiKey,
                models: selectedModels, existingNames: store.providers.map(\.displayName), allowKeyless: true)
        if let problem, problem != .noModels {
            formProblem = problem.message
            return
        }
        if problem == .noModels, fetchedModels.isEmpty {
            await probe()
            guard !selectedModels.isEmpty else {
                formProblem = probeOutcome?.headline()
                return
            }
        }
        if selectedModels.isEmpty {
            formProblem = ProviderRegistry.DraftProblem.noModels.message
            return
        }
        formProblem = nil
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok: Bool
        if let editing {
            ok = await store.updateProvider(entry: editing, baseURL: address, newKey: apiKey,
                                            models: selectedModels, appState: appState)
        } else {
            ok = await store.addProvider(name: name.trimmingCharacters(in: .whitespaces), baseURL: address,
                                         apiKey: apiKey, models: selectedModels, makeDefault: makeDefaultOnAdd, appState: appState)
        }
        if ok {
            onDone(true)
            dismiss()
        } else {
            formProblem = store.notice ?? L10n.string("保存没完成，请稍后再试。")
        }
    }
}
