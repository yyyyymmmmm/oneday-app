import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 目标编辑与委派表单：统一为原生 iOS 26 Form，告别手绘 ScrollView + .odGroup()。

/// 目标编辑（sheet）：草稿编辑——标题/备注/类别在本地草稿里改，
/// 保存时一次 PATCH＋回读对账确认（GoalsStore.saveEdits）。
struct GoalEditView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let store: GoalsStore
    let goalID: String

    @State private var title: String
    @State private var note: String
    @State private var category: GoalCategory?
    @State private var isSaving = false
    @State private var saveError: String?

    init(store: GoalsStore, goalID: String) {
        self.store = store
        self.goalID = goalID
        let goal = store.goal(id: goalID)
        _title = State(initialValue: goal?.title ?? "")
        _note = State(initialValue: goal?.note ?? "")
        // 分类读布局账呈现值（与列表同一份），看板
        // 任务本体无分类列、恒为 nil，不许拿它当初值
        _category = State(
            initialValue: store.effectiveCategory(goalID: goalID)
        )
    }

    private var acting: Bool {
        isSaving || store.actingIDs.contains(goalID)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("标题") {
                        TextField("目标标题", text: $title)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("备注") {
                        TextField("可选", text: $note, axis: .vertical)
                            .lineLimit(2...5)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("类别", selection: $category) {
                        Text("未分类")
                            .tag(GoalCategory?.none)
                        ForEach(
                            GoalCategory.creationOrder, id: \.self
                        ) { option in
                            Text(option.title)
                                .tag(GoalCategory?.some(option))
                        }
                    }
                } header: {
                    SettingsSectionHeader("目标")
                } footer: {
                    if let error = saveError ?? store.notes[goalID] {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .navigationTitle("编辑目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") {
                        Task { await save() }
                    }
                    .disabled(acting || title.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty)
                }
            }
        }
        .fullscreenPopBridge()
    }

    private func save() async {
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        let ok = await store.saveEdits(
            appState: appState, goalID: goalID, title: title,
            note: note
        )
        guard ok else {
            saveError = store.notes[goalID]
            return
        }
        if store.effectiveCategory(goalID: goalID) != category {
            let categoryOK = await store.setCategory(
                appState: appState, goalID: goalID, category: category
            )
            guard categoryOK else {
                saveError = store.notes[goalID]
                    ?? L10n.string("分类更新失败，请稍后再试。")
                return
            }
        }
        dismiss()
    }
}

/// 委派表单（sheet）：一件事的标题；提交走 GoalsStore.delegateTask，
/// 确认落定才关表单，失败原因留表单内。
struct GoalDelegateView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let store: GoalsStore
    let goal: BridgeGoal

    @State private var title = ""
    @State private var isSubmitting = false
    @State private var submitError: String?

    private var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "如：把发言稿打印两份",
                        text: $title, axis: .vertical
                    )
                    .lineLimit(2...4)
                } header: {
                    SettingsSectionHeader("要办的事")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("这会在「\(goal.title)」下添加一项待办。保存后可在任务详情中选择「交给 AI」，执行过程和结果会回到这项待办。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                        if let submitError {
                            Text(submitError)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.danger)
                        }
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .navigationTitle("安排一件事")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "安排中…" : "安排") {
                        Task { await submit() }
                    }
                    .disabled(!isValid || isSubmitting)
                }
            }
        }
        .fullscreenPopBridge()
    }

    private func submit() async {
        isSubmitting = true
        submitError = nil
        defer { isSubmitting = false }
        let ok = await store.delegateTask(
            appState: appState, goalID: goal.id, title: title
        )
        if ok {
            dismiss()
        } else {
            submitError = store.notes[goal.id]
                ?? L10n.string("安排失败，请稍后再试。")
        }
    }
}

enum GoalReflectionKind: String, Identifiable {
    case thought, review
    var id: Self { self }
    var title: String { L10n.string(self == .thought ? "我的思路" : "回顾与调整") }
}

struct GoalReflectionForm: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let kind: GoalReflectionKind
    let goalID: String
    let store: GoalsStore

    @State private var observation = ""
    @State private var cue = ""
    @State private var action = ""
    @State private var saving = false

    private var hasPlan: Bool { !clean(cue).isEmpty || !clean(action).isEmpty }
    private var valid: Bool {
        !clean(observation).isEmpty && (!hasPlan || (!clean(cue).isEmpty && !clean(action).isEmpty))
    }
    private func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.string(kind == .thought ? "我想怎么做" : "实际发生了什么")) {
                    TextField(L10n.string(kind == .thought ? "这个目标对我有什么意义？" : "上次尝试有什么结果？遇到了什么阻碍？"),
                              text: $observation, axis: .vertical)
                        .lineLimit(3...10)
                }
                Section {
                    TextField("当什么情况出现时", text: $cue, axis: .vertical)
                    TextField("我就做哪一件具体的事", text: $action, axis: .vertical)
                } header: {
                    Text("下一步（可选）")
                } footer: {
                    if hasPlan && (clean(cue).isEmpty || clean(action).isEmpty) {
                        Text("写全触发情境和行动，即可保存这个计划。")
                    }
                }
                if let error = store.notes[goalID] {
                    Text(error).foregroundStyle(DesignTokens.danger)
                }
            }
            .disabled(saving)
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "保存中…" : "保存") {
                        saving = true
                        var body = "**\(kind.title)**\n\n\(clean(observation))"
                        if hasPlan { body += "\n\n" + L10n.format("当%@，我就%@。", clean(cue), clean(action)) }
                        Task {
                            let saved = await store.addEntry(appState: appState, goalID: goalID, body: body)
                            saving = false
                            if saved { dismiss() }
                        }
                    }
                    .disabled(saving || !valid)
                }
            }
        }
    }
}

struct GoalQuickAddView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var title = ""
    @State private var key = UUID().uuidString
    @State private var saving = false
    @State private var error: String?
    let store: GoalsStore

    var body: some View {
        NavigationStack {
            Form {
                Section("待办名称") {
                    TextField("要做什么？", text: $title)
                        .accessibilityLabel("待办名称")
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .onChange(of: title) { key = UUID().uuidString }
                }
                if let error { Text(error).foregroundStyle(DesignTokens.danger) }
            }
            .disabled(saving)
            .navigationTitle("添加待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "保存中…" : "保存", action: save)
                        .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving, !trimmed.isEmpty else { return }
        saving = true
        error = nil
        Task {
            let saved = await store.create(appState: appState, title: trimmed, note: "", personalTaskKey: key)
            saving = false
            if saved { dismiss() } else { error = store.createError ?? L10n.string("保存失败，请重试。") }
        }
    }
}
