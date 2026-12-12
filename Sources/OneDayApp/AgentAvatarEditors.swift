import OneDayCore
import OneDayDesign
import PhotosUI
import SwiftUI

/// 身份写穿失败的人话出口（§253 编辑器共用）：
/// IdentityBridgeError 的 failed 文案已过 §232 安全
/// 门、原样呈现；无钥/未授权/未知错误落编辑器侧通
/// 用人话，不露任何内部细节
private func identityWriteErrorText(_ error: Error) -> String {
    switch error as? IdentityBridgeError {
    case .noKey:
        return L10n.string("还没连上服务器，先完成连接再试。")
    case .unauthorized:
        return L10n.string("登录已失效，重新登录后再试。")
    case .bridgeMissing:
        return L10n.string("身份连接还没开通，本机形象已保存。")
    case .failed(let message):
        return message
    case nil:
        return L10n.string("保存失败，再试一次。")
    }
}

/// 智能体动态头像编辑器（冷感流体光球 + 实时 5 态动效预览 + 自定义相册）：
/// 彻底移除毛绒衣橱概念，聚焦「光球配色 + 状态反馈预览 + 自定义照片」。
struct AgentAvatarEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var isSaving = false
    @State private var errorText: String?
    /// 预览区实时状态动效：idle / working / creating / waiting / milestone
    @State private var previewMotion: BotAvatarMotionState = .idle
    /// 点选即时预览（不等写穿回读）；nil＝跟商店真值
    @State private var previewPresetID: String?
    @State private var previewIsCustom = false

    private var store: AgentProfileStore { appState.agentProfileStore }

    private var allPresets: [AgentAvatarPreset] {
        AgentAvatarPreset.all
    }

    /// 大预览用的 preset：本地点选优先，保证切换配色立刻看到
    private var livePreviewPresetID: String? {
        if previewIsCustom { return nil }
        if let previewPresetID { return previewPresetID }
        return appState.agentCharacterPresetID
    }

    private var currentPalette: PresenceOrbPalette {
        PresenceOrbPalette.resolve(presetID: livePreviewPresetID)
    }

    private var currentPresetTitle: String {
        if previewIsCustom {
            return L10n.string("自定义照片")
        }
        return L10n.string("动态头像 · ") + currentPalette.title
    }

    private let gridColumns = Array(
        repeating: GridItem(.flexible(), spacing: OneDayMetrics.spacingSM),
        count: 2
    )

    var body: some View {
        NavigationStack {
            List {
                previewSection
                orbPaletteSection
                photoPickerSection
                motionPreviewSection
            }
            .settingsListLayout()
            .navigationTitle("动态头像")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(isSaving)
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await loadPickedPhoto(item) }
            }
            .onAppear { syncPreviewFromStore() }
            .onChange(of: store.revision) { _, _ in
                if previewPresetID == nil, !previewIsCustom {
                    syncPreviewFromStore()
                }
            }
        }
        .fullscreenPopBridge()
        .tint(DesignTokens.accent)
        .presentationBackground(DesignTokens.pageBackground)
    }

    private func syncPreviewFromStore() {
        switch store.currentAvatarSelection {
        case .preset(let id):
            previewPresetID = id
            previewIsCustom = false
        case .custom:
            previewPresetID = nil
            previewIsCustom = true
        case nil:
            previewPresetID = AgentAvatarPreset.defaultID
            previewIsCustom = false
        }
    }

    // MARK: - 顶部大预览（124pt 流体光球 + 同色系冷光晕）

    private var previewSection: some View {
        Section {
            VStack(spacing: OneDayMetrics.spacingSM) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    currentPalette.primaryGlow.opacity(0.24),
                                    .clear,
                                ],
                                center: .center,
                                startRadius: 12,
                                endRadius: 94
                            )
                        )
                        .frame(width: 176, height: 176)

                    AgentLiveAvatarView(
                        presetID: livePreviewPresetID,
                        fallback: appState.agentAvatarImage,
                        diameter: 124,
                        motion: previewMotion
                    )
                    .id(livePreviewPresetID ?? "custom")
                }

                VStack(spacing: 3) {
                    Text(currentPresetTitle)
                        .font(.headline)
                        .foregroundStyle(DesignTokens.pageText)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: currentPresetTitle)
                    Text(appState.agentDisplayName)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.pageHint)
                    Text(previewIsCustom ? "已使用自定义照片" : currentPalette.motionCaption)
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.pageHint)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, OneDayMetrics.spacingS)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - 状态动效预览

    private var motionPreviewSection: some View {
        Section {
            HubChoiceBar(
                label: "状态预览", selection: $previewMotion,
                choices: [(.idle, "待命"), (.working, "处理"), (.creating, "生成"),
                          (.waiting, "等待"), (.milestone, "完成")]
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            SettingsSectionHeader("状态动效预览")
        }
    }

    // MARK: - 天体动态头像选择（太阳 · 月亮 · 星星）

    private var orbPaletteSection: some View {
        Section {
            LazyVGrid(columns: gridColumns, spacing: OneDayMetrics.spacingSM) {
                ForEach(allPresets) { preset in
                    presetGridCell(preset)
                }
            }
            .padding(.vertical, OneDayMetrics.spacingS)
        } header: {
            SettingsSectionHeader("选择动态头像")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    // MARK: - 相册选图

    private var photoPickerSection: some View {
        Section {
            PhotosPicker(
                selection: $photoItem,
                matching: .images,
                photoLibrary: .shared()
            ) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "photo.on.rectangle")
                    Text("从相册选择自定义头像")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.settingsText)
                    Spacer()
                    if store.currentAvatarSelection == .custom {
                        SettingsStatusPill(text: "使用中", tone: .healthy)
                    }
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .disabled(isSaving)
            .accessibilityLabel(
                store.currentAvatarSelection == .custom
                    ? L10n.string("从相册选择自定义头像") + "，"
                        + L10n.string("已选")
                    : L10n.string("从相册选择自定义头像")
            )
            .accessibilityAddTraits(
                store.currentAvatarSelection == .custom
                    ? [.isSelected] : []
            )
            if isSaving {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    ProgressView()
                    Text("正在保存…")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.danger)
            }
        } footer: {
            Text("头像设置会同步到你的服务器，所有端实时保持一致。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.pageHint)
        }
        .settingsSectionRows(settingsRowSurface)
    }

    @ViewBuilder
    private func presetGridCell(_ preset: AgentAvatarPreset) -> some View {
        let selected = (previewPresetID == preset.id && !previewIsCustom)
            || (previewPresetID == nil
                && !previewIsCustom
                && store.currentAvatarSelection == .preset(id: preset.id))
        let palette = PresenceOrbPalette.resolve(presetID: preset.id)
        Button {
            Haptics.selection()
            selectPreset(preset)
        } label: {
            VStack(spacing: 8) {
                DynamicPresenceOrbView(
                    diameter: 56,
                    motion: selected ? previewMotion : .idle,
                    palette: palette
                )
                .frame(width: 60, height: 60)
                .padding(4)
                .overlay {
                    if selected {
                        Circle()
                            .stroke(DesignTokens.accent, lineWidth: 2.4)
                    }
                }
                Text(preset.displayName)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? DesignTokens.accent : DesignTokens.settingsText)
                    .lineLimit(1)
                Text(palette.motionCaption)
                    .font(.caption2)
                    .foregroundStyle(DesignTokens.settingsHint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                selected ? DesignTokens.accent.opacity(0.10) : Color.clear,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            selected
                ? preset.displayName + "，" + L10n.string("已选")
                : preset.displayName
        )
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func shufflePalette() {
        let currentID = previewPresetID
            ?? {
                if case .preset(let id) = store.currentAvatarSelection {
                    return id
                }
                return nil
            }()
        let candidates = allPresets.filter { $0.id != currentID }
        guard let next = candidates.randomElement() ?? allPresets.first else { return }
        Haptics.selection()
        selectPreset(next)
    }

    private func selectPreset(_ preset: AgentAvatarPreset) {
        photoItem = nil
        previewPresetID = preset.id
        previewIsCustom = false
        guard store.currentAvatarSelection
                != .preset(id: preset.id) else { return }
        isSaving = true
        errorText = nil
        Task {
            do {
                try await appState.selectAvatarPreset(id: preset.id)
            } catch {
                errorText = identityWriteErrorText(error)
            }
            isSaving = false
        }
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        errorText = nil
        guard let data = try? await item.loadTransferable(
            type: Data.self
        ) else {
            guard photoItem == item else { return }
            errorText = L10n.string("这张图读不出来，换一张试试。")
            photoItem = nil
            return
        }
        guard photoItem == item else { return }
        previewIsCustom = true
        previewPresetID = nil
        isSaving = true
        do {
            try await appState.setCustomAvatar(imageData: data)
        } catch {
            syncPreviewFromStore()
            errorText = identityWriteErrorText(error)
        }
        isSaving = false
        photoItem = nil
    }
}

/// 编辑名称（0.36.22 立、§253 改写穿）：改的就是服
/// 务器上的身份名本身——经桥写口写穿（服务端复校、
/// 带备份与留痕），成功后全 App 以回读刷新。旧「本
/// 机显示名覆盖＋恢复自动」整套退役：名字只有一份、
/// 没有第二层。校验与服务端同口径（Core AgentName-
/// Edit：≤20 字、无句读、非结构词），不合口径不许
/// 保存并明示原因，不静默截断用户输入。
struct AgentNameEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss

    @State private var draft: String
    @State private var isSaving = false
    @State private var errorText: String?

    init(initialName: String) {
        _draft = State(initialValue: initialName)
    }

    /// 净化后的可存名（与服务端校验同口径）；nil＝
    /// 不合口径（空/超长/带句读/结构词），不许保存
    private var sanitizedName: String? {
        AgentNameEdit.sanitizedRename(draft)
    }

    /// 与现行名相同：保存即关闭、不发无谓写穿
    private var isUnchanged: Bool {
        sanitizedName != nil
            && sanitizedName == appState.identityName
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $draft)
                        .foregroundStyle(DesignTokens.settingsText)
                        .autocorrectionDisabled()
                        .disabled(isSaving)
                } footer: {
                    if sanitizedName == nil {
                        Text("名字不能为空，最多 20 个字，且不能带标点。")
                            .foregroundStyle(DesignTokens.danger)
                    } else {
                        Text("改名会直接改服务器上的身份名，所有地方看到的都会跟着变。")
                            .foregroundStyle(DesignTokens.pageHint)
                    }
                }
                .listRowBackground(settingsRowSurface)
                if isSaving {
                    Section {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            ProgressView()
                            Text("正在保存…")
                                .foregroundStyle(DesignTokens.settingsHint)
                        }
                    }
                    .listRowBackground(settingsRowSurface)
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.danger)
                    }
                    .listRowBackground(settingsRowSurface)
                }
            }
            .settingsFormLayout()
            .navigationTitle("编辑名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(
                            sanitizedName == nil || isSaving
                        )
                }
            }
        }
        .fullscreenPopBridge()
        .tint(DesignTokens.accent)
        .presentationBackground(DesignTokens.pageBackground)
    }

    private func save() {
        guard let name = sanitizedName else { return }
        if isUnchanged {
            dismiss()
            return
        }
        isSaving = true
        errorText = nil
        Task {
            do {
                try await appState.renameAgent(to: name)
                dismiss()
            } catch {
                errorText = identityWriteErrorText(error)
            }
            isSaving = false
        }
    }
}
