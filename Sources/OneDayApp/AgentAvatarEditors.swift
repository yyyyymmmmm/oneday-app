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

/// Read the same selection and image revision as the chat header. A failed save
/// leaves the previous avatar selected, including when the photo could not be loaded.
struct AgentAvatarEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var showingPhotoPicker = false
    @State private var isSaving = false
    @State private var errorText: String?

    private var store: AgentProfileStore { appState.agentProfileStore }
    private var isUsingPhoto: Bool { store.currentAvatarSelection == .custom }

    var body: some View {
        NavigationStack {
            List {
                previewSection
                selectionSection
            }
            .settingsListLayout()
            .navigationTitle("头像")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(isSaving)
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                save(photo: item)
            }
        }
        .interactiveDismissDisabled(isSaving)
        .fullscreenPopBridge()
        .tint(DesignTokens.accent)
        .presentationBackground(DesignTokens.pageBackground)
    }

    private var previewSection: some View {
        Section {
            VStack(spacing: OneDayMetrics.spacingM) {
                TiantianPreviewButton(enabled: !isUsingPhoto) {
                    AgentPresenceAvatar(diameter: 124, motion: .idle)
                }
                Text(appState.agentDisplayName)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignTokens.pageText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, OneDayMetrics.spacingS)
            .listRowBackground(Color.clear)
        }
    }

    private var selectionSection: some View {
        Section {
            Button {
                guard isUsingPhoto else { return }
                Haptics.selection()
                save(photo: nil)
            } label: {
                Self.selectionRow(L10n.string(AgentAvatarPreset.tiantian.displayName), selected: !isUsingPhoto, tint: DesignTokens.linkText(on: settingsRowSurface)) {
                    TiantianAvatar(diameter: OneDayMetrics.spacingXL, motion: .idle)
                        .environment(\.avatarStaticFrame, true)
                }
            }
            .buttonStyle(.settingsRow)
            .disabled(isSaving)
            .accessibilityAddTraits(isUsingPhoto ? [] : .isSelected)
            .accessibilityIdentifier("avatar.tiantian")

            Button {
                showingPhotoPicker = true
            } label: {
                Self.selectionRow(L10n.string("从相册选择"), selected: isUsingPhoto, tint: DesignTokens.linkText(on: settingsRowSurface)) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
                        .foregroundStyle(DesignTokens.linkText(on: settingsRowSurface))
                }
            }
            .disabled(isSaving)
            .accessibilityAddTraits(isUsingPhoto ? .isSelected : [])
            .accessibilityIdentifier("avatar.photos")
            .photosPicker(isPresented: $showingPhotoPicker, selection: $photoItem, matching: .images)

            if isSaving {
                ProgressView("正在保存…")
                    .foregroundStyle(DesignTokens.settingsHint)
            }
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
        .settingsSectionRows(settingsRowSurface)
    }

    nonisolated private static func selectionRow<Icon: View>(
        _ title: String, selected: Bool, tint: Color, @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            icon()
                .frame(width: OneDayMetrics.spacingXL, height: OneDayMetrics.spacingXL)
                .accessibilityHidden(true)
            Text(title)
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.settingsText)
            Spacer(minLength: OneDayMetrics.spacingS)
            if selected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }

    private func save(photo: PhotosPickerItem?) {
        guard !isSaving else { return }
        let owner = appState.accountGeneration
        isSaving = true
        errorText = nil
        Task {
            defer {
                photoItem = nil
                isSaving = false
            }
            guard owner == appState.accountGeneration else { return }
            do {
                if let photo {
                    let data = try? await photo.loadTransferable(type: Data.self)
                    guard owner == appState.accountGeneration, photoItem == photo else { return }
                    guard let data else {
                        errorText = L10n.string("这张图读不出来，换一张试试。")
                        return
                    }
                    try await appState.setCustomAvatar(imageData: data)
                } else {
                    try await appState.selectAvatarPreset(id: AgentAvatarPreset.defaultID)
                }
            } catch {
                guard owner == appState.accountGeneration else { return }
                errorText = identityWriteErrorText(error)
            }
        }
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
