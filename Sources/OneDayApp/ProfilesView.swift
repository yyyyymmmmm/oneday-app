import OneDayDesign
import OneDayCore
import SwiftUI

/// 装包链本地失败口径（§393）：上传后回读对账
/// 不过——字节没在服务器上落到预期形态，不进
/// 导入段、如实报，不冒充服务端错误
enum PackageInstallError: Error {
    case readbackMismatch

    var message: String {
        switch self {
        case .readbackMismatch:
            return L10n.string("包已上传，但核对没对上（服务器上的包大小和手机里的不一致），已停下、没有继续导入。")
        }
    }
}

/// 配置档案页（设置·智能体）：档案列表＋切换＋当前
/// 档案的人设入口（台账 198 收敛 S12）。页题与设置
/// 目录题对齐「配置档案」（S9，此前页题只写「档案」）。
/// 切换走 POST /api/profiles/active {name}，切换后新对话
/// 使用该档案的模型/技能/记忆（已有数据不迁移）。
/// P10 补齐增删与导入导出：新建（可复制来源）/删除
/// （当前与默认档案不给删）/导出（包生成在服务器、
/// 回执路径展示）/导入（收服务器路径——导出产物同机
/// 导回的正道；本机文件无上传通道，不假装能传文件）。
/// 全部写动作回读列表对账，没在列表里确认到不报成功。
///
/// §393（台账 165 智能体成包）：P10「本机文件无上
/// 传通道」的前提已被文件面组合证伪——文件面下载
/// /上传端点实存（托管根锁 HERMES_HOME、导出落点
/// profile-exports 在根内），成包三件就此补齐：导
/// 出包可下载到手机并分享、手机里的包可装到当前连
/// 着的任意服务器（上传→回读→导入→回读四段对
/// 账）、装前有真解包清单预览。服务端零新增端点。
struct ProfilesView: View {
    @Environment(AppState.self) private var appState

    @State private var profiles: [ProfileItem] = []
    @State private var activeName: String?
    @State private var errorMessage: String?
    @State private var isLoading = false
    // 287 件六：切换档案是纯切换，确认已摘
    // （pendingSwitch 状态随之退役）
    @State private var notice: String?
    @State private var showCreateSheet = false
    @State private var showImportSheet = false
    @State private var deleteTarget: ProfileItem?
    @State private var exportingProfile: ProfileItem?
    @State private var editingProfile: ProfileItem?

    var body: some View {
        List {
            Section {
                NavigationLink(value: SettingsRoute.identity) {
                    HStack(spacing: 14) {
                        AgentPresenceAvatar(diameter: 48, motion: .idle)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(appState.agentDisplayName).font(.headline)
                            Text("形象与名称").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .listRowBackground(DesignTokens.rowBackground)

            if !profiles.isEmpty {
                DisclosureGroup("统计") {
                    SettingsKPIRow(items: [
                        .init(title: L10n.string("配置档案"), value: "\(profiles.count)"),
                        .init(title: L10n.string("当前使用"), value: activeName ?? "default", valueColor: DesignTokens.accent),
                        .init(title: L10n.string("运行中网关"), value: "\(profiles.filter { $0.gatewayRunning == true }.count)"),
                    ])
                }
                .foregroundStyle(DesignTokens.primaryText)
                .listRowBackground(DesignTokens.rowBackground)

                Section {
                    ForEach(profiles) { profile in
                        profileRow(profile)
                    }
                } header: {
                    SettingsSectionHeader(L10n.string("配置档案"))
                } footer: {
                    Text("每个档案拥有独立的人设、模型、技能与记忆库；左滑可删除或导出档案包（当前使用中与默认档案不可删除）。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                Section {
                    PersonaEntryRow()
                } header: {
                    SettingsSectionHeader(L10n.string("当前档案人设"))
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else if let errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                        InlineError(errorMessage)
                        Button("重试") { Task { await load() } }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                    .padding(.vertical, OneDayMetrics.spacingS)
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                Section {
                    SettingsInlineLoadingRow(message: L10n.string("正在读取档案…"))
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            if let notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .settingsListLayout()
        .navigationTitle("档案")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Label("新建档案", systemImage: "plus")
                    }
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("导入档案", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建或导入档案")
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $showCreateSheet) {
            CreateProfileSheet(existingNames: profiles.map(\.name)) { name, cloneFrom in
                await createProfile(name: name, cloneFrom: cloneFrom)
            }
        }
        .sheet(isPresented: $showImportSheet) {
            ImportProfileSheet(
                existingNames: profiles.map(\.name),
                onImportPath: { archive, name in
                    await importProfile(archive: archive, name: name)
                },
                onInstallLocal: { data, fileName, name in
                    await installLocalPackage(
                        data: data, fileName: fileName, name: name
                    )
                }
            )
        }
        .sheet(item: $exportingProfile) { profile in
            ProfileExportSheet(profile: profile)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $editingProfile) { profile in
            ProfileDetailEditSheet(
                profile: profile,
                isActive: profile.name == activeName,
                existingNames: profiles.map(\.name),
                onSaved: { message in
                    notice = message
                    await load()
                }
            )
        }
        .confirmAlert(
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            title: L10n.string("删除档案？"),
            message: deleteTarget.map {
                L10n.format("将删除档案「%@」的配置与记忆，此操作不可恢复。", $0.name)
            },
            actionTitle: L10n.string("删除")
        ) {
            if let profile = deleteTarget {
                Task { await deleteProfile(profile) }
            }
            deleteTarget = nil
        }
    }

    private func profileRow(_ profile: ProfileItem) -> some View {
        let isActive = profile.name == activeName
        return HStack(spacing: OneDayMetrics.spacingSM) {
            Button {
                if !isActive {
                    Task { await switchTo(profile) }
                }
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            if profile.isDefault == true {
                                Text("默认")
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        Text(subtitle(profile))
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: OneDayMetrics.spacingS)
                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                }
                .padding(.vertical, 8)
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                editingProfile = profile
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑档案 \(profile.name)")
        }
        .springSwipeActions(trailing: [
            SpringSwipeAction(
                "导出", systemImage: "square.and.arrow.up",
                tint: DesignTokens.secondaryText
            ) {
                Haptics.selection()
                exportingProfile = profile
            },
            .destructive(isEnabled: !isActive && profile.isDefault != true) {
                Haptics.impact(.light)
                deleteTarget = profile
            },
        ])
        .contextMenu {
            Button("编辑档案配置与专属模型") {
                editingProfile = profile
            }
            if !isActive {
                Button("切换到此档案") {
                    Task { await switchTo(profile) }
                }
            }
            Button("导出档案包") {
                exportingProfile = profile
            }
            if !isActive && profile.isDefault != true {
                Button("删除档案", role: .destructive) {
                    deleteTarget = profile
                }
            }
        }
    }

    private func subtitle(_ profile: ProfileItem) -> String {
        var parts: [String] = []
        if let desc = profile.description, !desc.isEmpty {
            parts.append(desc)
        }
        if let model = profile.model, !model.isEmpty {
            parts.append(model)
        }
        if let count = profile.skillCount {
            parts.append(L10n.format("技能 %lld", Int64(count)))
        }
        if profile.gatewayRunning == true {
            parts.append(L10n.string("网关运行中"))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let list = appState.performAdmin { client, config in
                try await client.profiles(config: config)
            }
            async let active = appState.performAdmin { client, config in
                try await client.activeProfileName(config: config)
            }
            profiles = try await list
            activeName = try await active
            errorMessage = nil
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("档案没读出来，可能是网络或服务暂时没响应")
        }
    }

    private func switchTo(_ profile: ProfileItem) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.setActiveProfile(config: config, name: profile.name)
            }
            activeName = profile.name
            appState.refreshAfterProfileSwitch()
            notice = L10n.format("已切换到档案 %@。", profile.name)
        } catch {
            // 回执不明先回读当前档案名定性（审计
            // 9d 同族）：已切过去就是已生效
            if ReceiptAmbiguity.isAmbiguous(error) {
                let active = try? await appState.performAdmin {
                    client, config in
                    try await client.activeProfileName(config: config)
                }
                if let active, active == profile.name {
                    activeName = profile.name
                    appState.refreshAfterProfileSwitch()
                    notice = L10n.format("已切换到档案 %@。", profile.name)
                } else if active != nil {
                    notice = (error as? HermesError)?.userMessage
                        ?? L10n.string("切换失败，请稍后再试。")
                } else {
                    notice = L10n.string("切换回执未确认，当前档案也没读回来，请稍后刷新核对。")
                }
            } else {
                notice = (error as? HermesError)?.userMessage ?? L10n.string("切换失败，请稍后再试。")
            }
        }
    }

    /// 新建：POST 后回读列表，名字出现才算建成（返回给
    /// 表单决定是否关闭）
    private func createProfile(name: String, cloneFrom: String?) async -> Bool {
        do {
            try await appState.performAdmin { client, config in
                try await client.createProfile(
                    config: config, name: name, cloneFrom: cloneFrom
                )
            }
        } catch {
            // 回执不明先回读名单定性（审计 9d 同
            // 族）：名字已在名单里就是已建成，不许
            // 报失败让用户重建撞同名
            if ReceiptAmbiguity.isAmbiguous(error) {
                await load()
                if profiles.contains(where: { $0.name == name }) {
                    notice = L10n.format("已新建档案 %@。", name)
                    return true
                }
                if errorMessage != nil {
                    notice = L10n.string("创建回执未确认，名单也没读回来，请稍后刷新核对。")
                    return false
                }
            }
            notice = (error as? HermesError)?.userMessage ?? L10n.string("档案创建失败。")
            return false
        }
        await load()
        let confirmed = profiles.contains { $0.name == name }
        notice = confirmed
            ? L10n.format("已新建档案 %@。", name)
            : L10n.string("已提交创建，但列表里还没出现，请下拉刷新核对。")
        return confirmed
    }

    /// 导入：填了新名按新名对账；没填名无法预知包内
    /// 名字，只报已提交、请用户在列表核对
    private func importProfile(archive: String, name: String?) async -> Bool {
        do {
            try await appState.performAdmin { client, config in
                try await client.importProfile(
                    config: config, archive: archive, name: name
                )
            }
        } catch {
            // 回执不明先回读名单定性（审计 9d 同
            // 族）：填了名按名核对；没填名无从核
            // 对，只报未确认不报失败
            if ReceiptAmbiguity.isAmbiguous(error) {
                if let name, !name.isEmpty {
                    await load()
                    if profiles.contains(where: { $0.name == name }) {
                        notice = L10n.format("已导入档案 %@。", name)
                        return true
                    }
                    if errorMessage != nil {
                        notice = L10n.string("导入回执未确认，名单也没读回来，请稍后刷新核对。")
                        return false
                    }
                } else {
                    notice = L10n.string("导入回执未确认，请在列表里核对新档案是否出现。")
                    return false
                }
            }
            notice = (error as? HermesError)?.userMessage ?? L10n.string("档案导入失败。")
            return false
        }
        await load()
        if let name, !name.isEmpty {
            let confirmed = profiles.contains { $0.name == name }
            notice = confirmed
                ? L10n.format("已导入档案 %@。", name)
                : L10n.string("已提交导入，但列表里还没出现目标档案，请下拉刷新核对。")
            return confirmed
        }
        notice = L10n.string("已提交导入，请在列表里核对新档案是否出现。")
        return true
    }

    /// 装包（§393）：手机里的包字节装到当前服务
    /// 器——四段对账，缺一不报成：①上传到托管根
    /// profile-exports/（相对路径，文件面既有上
    /// 传端点）②回读该目录列表，同名条目在且字
    /// 节数一致、取其绝对路径 ③以该路径调导入
    /// ④回读档案列表，目标名出现才算装成。根路
    /// 径取文件面列表回执的 root/lockedRoot，不
    /// 猜服务器目录结构。
    private func installLocalPackage(
        data: Data, fileName: String, name: String
    ) async -> Bool {
        let relative = ProfilePackage.uploadRelativePath(
            fileName: fileName
        )
        let baseName = (relative as NSString).lastPathComponent
        do {
            let archivePath = try await appState
                .performAdmin { client, config in
                    let rootListing = try await client.files(
                        config: config, path: nil
                    )
                    let root = rootListing.lockedRoot
                        ?? rootListing.root
                        ?? rootListing.path
                    try await client.uploadFile(
                        config: config, path: relative,
                        dataURL: FileBrowserLogic.makeDataURL(
                            data: data, fileName: baseName
                        ),
                        overwrite: false
                    )
                    let dirListing = try await client.files(
                        config: config,
                        path: "\(root)/\(ProfilePackage.exportsDirectory)"
                    )
                    guard let entry = dirListing.entries
                        .first(where: {
                            $0.name == baseName && !$0.isDirectory
                        }),
                        entry.size == Int64(data.count)
                    else {
                        throw PackageInstallError.readbackMismatch
                    }
                    try await client.importProfile(
                        config: config, archive: entry.path,
                        name: name
                    )
                    return entry.path
                }
            _ = archivePath
        } catch let error as PackageInstallError {
            notice = error.message
            return false
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("装包失败，请稍后再试。")
            return false
        }
        await load()
        let confirmed = profiles.contains { $0.name == name }
        notice = confirmed
            ? L10n.format("已装入档案 %@。", name)
            : L10n.string("已提交装包，但列表里还没出现目标档案，请下拉刷新核对。")
        return confirmed
    }

    /// 删除：回读确认从列表消失才报已删
    private func deleteProfile(_ profile: ProfileItem) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteProfile(config: config, name: profile.name)
            }
        } catch {
            // 回执不明先回读名单定性（审计 9d 同
            // 族）：已从名单消失就是已删
            if ReceiptAmbiguity.isAmbiguous(error) {
                await load()
                if errorMessage != nil {
                    notice = L10n.string("删除回执未确认，名单也没读回来，请稍后刷新核对。")
                } else if !profiles.contains(where: { $0.name == profile.name }) {
                    notice = L10n.format("已删除档案 %@。", profile.name)
                } else {
                    notice = (error as? HermesError)?.userMessage ?? L10n.string("档案删除失败。")
                }
            } else {
                notice = (error as? HermesError)?.userMessage ?? L10n.string("档案删除失败。")
            }
            return
        }
        await load()
        notice = profiles.contains { $0.name == profile.name }
            ? L10n.string("已提交删除，但列表里仍有这个档案，请下拉刷新核对。")
            : L10n.format("已删除档案 %@。", profile.name)
    }
}

/// 新建档案表单（P10）：名称＋可选复制来源；同名在
/// 表单内先拦（服务端也会拒，客户端先拦少一次往返）
struct CreateProfileSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingNames: [String]
    /// 返回 true = 已在列表确认建成，表单才关闭
    let onCreate: (String, String?) async -> Bool

    @State private var name = ""
    /// "" = 不复制
    @State private var cloneFrom = ""
    @State private var isSubmitting = false
    @State private var failed = false

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    private var nameTaken: Bool {
        !trimmedName.isEmpty && existingNames.contains(trimmedName)
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty && !nameTaken && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("新档案名称", text: $name)
                        .autocorrectionDisabled()
                    if nameTaken {
                        Text("已有同名档案")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    }
                }
                Section("复制来源") {
                    Picker("从现有档案复制", selection: $cloneFrom) {
                        Text("不复制（空白新建）").tag("")
                        ForEach(existingNames, id: \.self) { item in
                            Text(item).tag(item)
                        }
                    }
                    Text("复制带上来源档案的模型与技能配置；对话与记忆不迁移。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                if failed {
                    Section {
                        InlineError(L10n.string("创建没有确认成功，请关闭后在列表里核对，或稍后重试。"))
                    }
                }
            }
            .settingsFormLayout()
            .navigationTitle("新建档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("创建") { Task { await submit() } }
                        .disabled(!canSubmit)
                }
            }
        }
        .fullscreenPopBridge()
    }

    private func submit() async {
        isSubmitting = true
        defer { isSubmitting = false }
        let ok = await onCreate(
            trimmedName, cloneFrom.isEmpty ? nil : cloneFrom
        )
        if ok {
            dismiss()
        } else {
            failed = true
        }
    }
}

/// 导入档案表单（P10＋§393 成包）：双模式——
/// 「手机里的包」是成包正道（在一台服务器导出
/// 下载到手机、切到另一台在这里装）；「服务器
/// 路径」保留 P10 同机导回形态。手机模式选中包
/// 先出真解包清单（Core ProfilePackage），解不
/// 开降级文件名推断并如实标注；装包走上传→回
/// 读→导入→回读四段（宿主 installLocalPackage）
struct ImportProfileSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingNames: [String]
    /// 服务器路径模式：返回 true = 已确认，关表
    let onImportPath: (String, String?) async -> Bool
    /// 手机包模式：（包字节, 包文件名, 导入名）
    let onInstallLocal: (Data, String, String) async -> Bool

    private enum Mode: String, CaseIterable {
        case localPackage = "手机里的包"
        case serverPath = "服务器路径"
    }

    @State private var mode: Mode = .localPackage
    // 服务器路径模式（P10 原形态）
    @State private var archive = ""
    @State private var pathName = ""
    // 手机包模式
    @State private var localPackages:
        [AgentPackageLibrary.LocalPackage] = []
    @State private var selectedFileName: String?
    @State private var selectedData: Data?
    @State private var manifest:
        ProfilePackage.Manifest?
    @State private var importName = ""
    @State private var showPicker = false
    @State private var pickFailed = false
    // 共用
    @State private var isSubmitting = false
    @State private var failed = false

    private var trimmedArchive: String {
        archive.trimmingCharacters(in: .whitespaces)
    }

    private var trimmedPathName: String {
        pathName.trimmingCharacters(in: .whitespaces)
    }

    private var trimmedImportName: String {
        importName.trimmingCharacters(in: .whitespaces)
    }

    private var nameVerdict:
        ProfilePackage.ImportNameVerdict {
        ProfilePackage.importNameVerdict(
            trimmedImportName, existingNames: existingNames
        )
    }

    private var localSizeAllowed: Bool {
        guard let selectedData else { return false }
        return FileBrowserLogic.isUploadSizeAllowed(
            byteCount: selectedData.count
        )
    }

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        switch mode {
        case .serverPath:
            return !trimmedArchive.isEmpty
        case .localPackage:
            return selectedData != nil
                && nameVerdict == .ok
                && localSizeAllowed
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("来源", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if mode == .serverPath {
                    serverPathSections
                } else {
                    localPackageSections
                }
                if failed {
                    Section {
                        InlineError(
                            mode == .serverPath
                                ? L10n.string("导入失败，请核对路径后重试。")
                                : L10n.string("装包失败，请关闭后在列表里核对，或稍后重试。")
                        )
                    }
                }
            }
            .settingsFormLayout()
            .pageSelectionMotion(mode)
            .navigationTitle("导入档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("导入") {
                        Task { await submit() }
                    }
                    .disabled(!canSubmit)
                }
            }
            .task { refreshLocalPackages() }
            // 选包走 DocumentPickerView 状态旗路
            // （.fileImporter 已退役，见其文件头）
            .fullScreenCover(isPresented: $showPicker) {
                DocumentPickerView(
                    allowsMultipleSelection: false,
                    onPick: { urls in
                        showPicker = false
                        handlePicked(urls)
                    },
                    onCancel: { showPicker = false }
                )
            }
        }
        .fullscreenPopBridge()
    }

    // MARK: 服务器路径模式（P10 原形态）

    @ViewBuilder
    private var serverPathSections: some View {
        Section("档案包路径") {
            TextField("服务器上的档案包路径", text: $archive)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Text("填导出时服务端回的那串路径，导回同一台服务器用。包在手机里（从别的服务器下载的）切到「手机里的包」。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        Section("导入为（可选）") {
            TextField("新档案名，留空用包内原名", text: $pathName)
                .autocorrectionDisabled()
        }
    }

    // MARK: 手机包模式（§393）

    @ViewBuilder
    private var localPackageSections: some View {
        Section("手机里的档案包") {
            if localPackages.isEmpty {
                Text("手机里还没有档案包。在任意一台服务器的档案行选「导出档案→下载到手机」，包就会出现在这里；也可以从文件里选一个包。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            ForEach(localPackages) { item in
                Button {
                    Haptics.selection()
                    selectLocalPackage(item.fileName)
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        VStack(
                            alignment: .leading,
                            spacing: OneDayMetrics.spacingMicro
                        ) {
                            Text(item.fileName)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(1)
                            Text(byteText(item.byteCount))
                                .font(.footnote)
                                .foregroundStyle(
                                    DesignTokens.secondaryText
                                )
                        }
                        Spacer()
                        if selectedFileName == item.fileName {
                            Image(systemName: "checkmark")
                                .foregroundStyle(DesignTokens.primaryText)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.settingsRow)
                .springSwipeActions(trailing: [
                    .destructive(L10n.string("删除副本"), doneTitle: L10n.string("已删除")) {
                        AgentPackageLibrary.delete(
                            fileName: item.fileName
                        )
                        if selectedFileName == item.fileName {
                            selectedFileName = nil
                            selectedData = nil
                            manifest = nil
                        }
                        refreshLocalPackages()
                    },
                ])
            }
            Button {
                showPicker = true
            } label: {
                Label("从文件选择档案包", systemImage: "folder")
            }
            if pickFailed {
                InlineError(L10n.string("这个文件读不出来，换一个包再试。"))
            }
        }
        if selectedData != nil {
            Section("包里是什么") {
                if let manifest {
                    LabeledContent(
                        "包内档案",
                        value: manifest.profileName
                    )
                    LabeledContent(
                        "文件",
                        value: L10n.format("%lld 个 · %@", Int64(manifest.fileCount), byteText(manifest.totalFileBytes))
                    )
                    LabeledContent(
                        "内容",
                        value: [
                            manifest.hasSoul ? L10n.string("有人设") : nil,
                            manifest.hasConfig ? L10n.string("有配置") : nil,
                        ].compactMap { $0 }
                            .joined(separator: " · ")
                            .ifEmpty("—")
                    )
                } else {
                    Text("这个包的清单读不出来（可能不是档案导出包，或包已损坏）。仍可试装——服务端导入时会校验，坏包会被拒绝。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                if !localSizeAllowed {
                    InlineError(L10n.string("包超过 25MB，手机上传通道装不了（与文件上传同一上限）。"))
                }
            }
            Section("装到这台服务器") {
                TextField("档案名", text: $importName)
                    .autocorrectionDisabled()
                switch nameVerdict {
                case .ok:
                    EmptyView()
                case .empty:
                    Text("给装好的档案起个名字（默认用包内原名）。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                case .reservedDefault:
                    Text("「default」是内置档案，不能作为导入名，换一个。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                case .alreadyExists:
                    Text("这台服务器上已有同名档案，换一个名字再装。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
                Text("装到当前连着的这台服务器；换一台装，先在服务器列表切换，再回这里选同一个包。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
    }

    private func byteText(_ bytes: Int64) -> String {
        L10n.fileSize(bytes)
    }

    private func refreshLocalPackages() {
        localPackages = AgentPackageLibrary.list()
        if selectedFileName == nil,
           let first = localPackages.first {
            selectLocalPackage(first.fileName)
        }
    }

    /// 选中包即真解包读清单（装前预览口），读
    /// 不出清单不拦——导入名退回文件名推断
    private func selectLocalPackage(_ fileName: String) {
        selectedFileName = fileName
        pickFailed = false
        guard let data = try? AgentPackageLibrary.read(
            fileName: fileName
        ) else {
            selectedData = nil
            manifest = nil
            return
        }
        selectedData = data
        manifest = ProfilePackage.manifest(tarGz: data)
        importName = manifest?.profileName
            ?? ProfilePackage.inferredName(
                fromFileName: fileName
            )
            ?? ""
    }

    /// 选到的文件先落本地库再选中（与下载到手
    /// 机的包同位管理，之后换服务器还能再装）
    private func handlePicked(_ urls: [URL]) {
        guard let url = urls.first,
              let data = try? Data(contentsOf: url)
        else {
            pickFailed = true
            return
        }
        let fileName = url.lastPathComponent
        do {
            try AgentPackageLibrary.save(
                data: data, fileName: fileName
            )
        } catch {
            pickFailed = true
            return
        }
        refreshLocalPackages()
        selectLocalPackage(fileName)
    }

    private func submit() async {
        isSubmitting = true
        defer { isSubmitting = false }
        let ok: Bool
        switch mode {
        case .serverPath:
            ok = await onImportPath(
                trimmedArchive,
                trimmedPathName.isEmpty ? nil : trimmedPathName
            )
        case .localPackage:
            guard let data = selectedData,
                  let fileName = selectedFileName
            else { return }
            ok = await onInstallLocal(
                data, fileName, trimmedImportName
            )
        }
        if ok {
            dismiss()
        } else {
            failed = true
        }
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

/// 导出结果（P10＋§393 成包）：打开即调导出端
/// 点；回执带路径就展示路径（可选中复制），没带
/// 就如实说没回路径——不编造下载链接。§393 补
/// 「下载到手机」：经文件面 download 端点取回字
/// 节、存本地包库（AgentPackageLibrary），之后
/// 可分享/存到文件，也可在导入面装到别的服务器
struct ProfileExportSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let profile: ProfileItem

    @State private var result: ProfileExportResult?
    @State private var failed = false
    @State private var downloadedURL: URL?
    @State private var isDownloading = false
    @State private var downloadFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
            if let result {
                if let reference = result.archiveReference {
                    Text("档案包已生成在服务器上：")
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text(reference)
                        .font(.metaMonospaced)
                        .foregroundStyle(DesignTokens.primaryText)
                        .textSelection(.enabled)
                    Text("需要恢复时，在「导入档案」里填这个路径即可导回。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                    // §393 成包：包离机——下载到
                    // 手机后可分享、也可装到别的
                    // 服务器（导入面「手机里的包」）
                    if let downloadedURL {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            ShareLink(item: downloadedURL) {
                                Label(
                                    "分享 / 存到文件",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            .buttonStyle(.odPrimary)
                        }
                        Text("已存到手机的档案包库：在另一台服务器上打开「导入档案→手机里的包」就能装上。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    } else {
                        Button {
                            Task {
                                await downloadPackage(
                                    reference: reference
                                )
                            }
                        } label: {
                            if isDownloading {
                                HStack(
                                    spacing: OneDayMetrics.spacingS
                                ) {
                                    ProgressView()
                                    Text("正在下载…")
                                }
                            } else {
                                Label(
                                    "下载到手机",
                                    systemImage: "square.and.arrow.down"
                                )
                            }
                        }
                        .buttonStyle(.odPrimary)
                        .disabled(isDownloading)
                        if downloadFailed {
                            InlineError(L10n.string("下载没成功，包还在服务器上（路径见上），稍后再试。"))
                        }
                    }
                } else {
                    Text("导出已完成，但服务端没有回档案包路径。")
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                }
            } else if failed {
                InlineError(L10n.string("导出失败，请稍后再试。"))
            } else {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在导出…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(OneDayMetrics.pageGutter)
        // 0.36.0（宪法 §5／审计 C9 同族）：撤居中
        // 标题与手写关闭——导出状态内容领头、关
        // 闭走系统下拉手势
        .task {
            do {
                result = try await appState.performAdmin { client, config in
                    try await client.exportProfile(
                        config: config, name: profile.name
                    )
                }
            } catch {
                failed = true
            }
        }
        .fullscreenPopBridge()
    }

    /// 下载到手机（§393）：文件面 download 端点
    /// 取原始字节（导出回执的绝对路径与文件面条
    /// 目路径同形态、直传），落本地包库；字节数
    /// 为零判失败，不存空包冒充成功
    private func downloadPackage(reference: String) async {
        isDownloading = true
        downloadFailed = false
        defer { isDownloading = false }
        do {
            let data = try await appState
                .performAdmin { client, config in
                    try await client.fileData(
                        config: config, path: reference
                    )
                }
            guard !data.isEmpty else {
                downloadFailed = true
                return
            }
            downloadedURL = try AgentPackageLibrary.save(
                data: data,
                fileName: (reference as NSString)
                    .lastPathComponent
            )
        } catch {
            downloadFailed = true
        }
    }
}

/// 人设入口行（台账 198 收敛 S12）：就绪闸门——共
/// 享枢纽 store 的 soul 已读到才给编辑入口（直达既
/// 有 SoulEditorView，编辑器本体与枢纽身份段共用一
/// 份）；未读到先经 store 补拉（loadIdentityIfNeeded
/// 自带在飞守卫），失败如实显行内错＋重试、不空开
/// 编辑器（空开会让用户对着空白草稿改、保存必失败）。
/// 已知边界：枢纽 store 的冻结档案名与本页刚切换的
/// 档案可能短暂不一致——编辑器保存侧有档案已切换
/// 的拒存兜底（saveSoul 的 .profileChanged），不会
/// 写错档案；真机时序列待验清单。
private struct PersonaEntryRow: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let store = appState.sharedHubStore()
        Group {
            if store.soulDocument != nil {
                NavigationLink {
                    SoulEditorView(store: store)
                } label: {
                    rowLabel
                }
                .buttonStyle(.odPressable)
            } else if store.identityFailed {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Text("人设没读出来，检查连接后再试。")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    Button("重试") {
                        Task { await store.loadIdentityIfNeeded() }
                    }
                    .font(.rowTitleL)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在读取人设…")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .task { await store.loadIdentityIfNeeded() }
            }
        }
    }

    private var rowLabel: some View {
        Text("编辑人设")
            .font(.rowTitleL)
            .foregroundStyle(DesignTokens.primaryText)
            .frame(maxWidth: .infinity, minHeight: OneDayMetrics.settingsRowHeight, alignment: .leading)
    }
}
