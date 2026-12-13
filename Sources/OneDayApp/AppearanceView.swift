import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 外观模式三档：跟随系统／浅色／深色。
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.string("跟随系统")
        case .light: return L10n.string("浅色")
        case .dark: return L10n.string("深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension ChatTextSizeTier {
    var fixedDynamicTypeSize: DynamicTypeSize? {
        switch self {
        case .system: return nil
        case .small: return .small
        case .standard: return .large
        case .large: return .xLarge
        case .xlarge: return .xxLarge
        }
    }
}

struct AppearanceView: View {
    var body: some View {
        List {
            AppearanceThemePackSection()
            AppearanceModeSection()
            AppearancePageBackgroundSection()
            AppearanceHeaderSection()
            AppearanceTextSizeSection()
            AppearanceAppIconRowSection()
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(OneDayMetrics.settingsSectionSpacing)
        .scrollContentBackground(.hidden)
        .background(DesignTokens.pageBackground)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppearanceModeSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @AppStorage(AppearanceStorageKeys.appearanceMode)
    private var appearanceModeRaw = AppearanceMode.system.rawValue

    var body: some View {
        Section {
            Picker("外观模式", selection: $appearanceModeRaw) {
                ForEach(AppearanceMode.allCases) { item in
                    Text(item.displayName).tag(item.rawValue)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            SettingsSectionHeader(L10n.string("外观模式"))
        }
        .listRowBackground(settingsRowSurface)
        .onChange(of: appearanceModeRaw) { _, raw in
            AppearanceWindowStyle.apply(raw)
            Haptics.selection()
        }
    }
}

private struct AppearancePageBackgroundSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @AppStorage(AppearanceStorageKeys.pageBackgroundStyle) private var storedStyle: String?
    @AppStorage(AppearanceStorageKeys.chatTheme) private var themeID: String?
    @AppStorage(AppearanceStorageKeys.chatBackgroundColorOverride) private var customColor = -1

    private func label(for style: PageBackgroundStyle) -> String {
        switch style {
        case .white: return L10n.string("纯白")
        case .softWhite: return L10n.string("柔白")
        case .lightGray: return L10n.string("浅灰")
        case .theme: return L10n.string("跟随主题")
        }
    }

    var body: some View {
        let selected = PageBackgroundStyle.selection(storedStyle, themeID: themeID)
        let custom = appearanceHexValid(customColor) != nil
        Section {
            Picker("页面背景", selection: Binding<String>(
                get: { custom ? "custom" : selected.rawValue },
                set: { raw in
                    guard let style = PageBackgroundStyle(rawValue: raw) else { return }
                    storedStyle = style.rawValue
                    customColor = -1
                    Haptics.selection()
                }
            )) {
                ForEach(PageBackgroundStyle.allCases, id: \.rawValue) { style in
                    Text(label(for: style)).tag(style.rawValue)
                }
                if custom { Text("自定义").tag("custom") }
            }
            .pickerStyle(.menu)
            .accessibilityLabel(L10n.string("页面背景"))
            .accessibilityValue(custom ? L10n.string("自定义") : label(for: selected))
            .accessibilityIdentifier("appearance.pageBackground")
        }
        .listRowBackground(settingsRowSurface)
    }
}

private struct AppearanceHeaderSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @AppStorage(AppearanceStorageKeys.showTopBarAvatar) private var showAvatar = true
    @AppStorage(AppearanceStorageKeys.showTopBarNameCapsule) private var showNameCapsule = true

    var body: some View {
        Section {
            Toggle("显示头像", isOn: $showAvatar)
                .accessibilityIdentifier("appearance.showTopBarAvatar")
            Toggle("显示姓名胶囊", isOn: $showNameCapsule)
                .accessibilityIdentifier("appearance.showTopBarNameCapsule")
        } header: {
            SettingsSectionHeader(L10n.string("顶部身份"))
        } footer: {
            Text("关闭两项后，顶部保留中枢入口。")
        }
        .tint(DesignTokens.accent)
        .listRowBackground(settingsRowSurface)
        .odSensoryFeedback(.selection, trigger: showAvatar)
        .odSensoryFeedback(.selection, trigger: showNameCapsule)
    }
}

private struct AppearanceTextSizeSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dynamicTypeSize) private var systemTypeSize

    @AppStorage(AppearanceStorageKeys.chatTextSize)
    private var chatTextSizeRaw = ChatTextSizeTier.system.rawValue

    @State private var lastIndex = 0

    private var tier: ChatTextSizeTier {
        ChatTextSizeTier(rawValue: chatTextSizeRaw) ?? .system
    }

    private var percent: Int {
        Self.percent(for: tier.fixedDynamicTypeSize ?? systemTypeSize)
    }

    static func percent(for size: DynamicTypeSize) -> Int {
        switch size {
        case .xSmall: return 82
        case .small: return 88
        case .medium: return 94
        case .large: return 100
        case .xLarge: return 112
        case .xxLarge: return 124
        case .xxxLarge: return 135
        case .accessibility1: return 165
        case .accessibility2: return 194
        case .accessibility3: return 235
        case .accessibility4: return 276
        case .accessibility5: return 312
        @unknown default: return 100
        }
    }

    private var indexBinding: Binding<Double> {
        Binding(
            get: {
                Double(ChatTextSizeTier.allCases.firstIndex(of: tier) ?? 0)
            },
            set: { newValue in
                let index = min(
                    ChatTextSizeTier.allCases.count - 1,
                    max(0, Int(newValue.rounded()))
                )
                guard index != lastIndex else { return }
                lastIndex = index
                Haptics.selection()
                chatTextSizeRaw = ChatTextSizeTier.allCases[index].rawValue
            }
        )
    }

    var body: some View {
        Section {
            // iOS「显示与亮度 › 文字大小」同形：两端小 A／
            // 大 A 夹滑杆，当前百分比放节头右侧
            Slider(
                value: indexBinding,
                in: 0...Double(ChatTextSizeTier.allCases.count - 1),
                step: 1
            ) {
                Text("文字大小")
            } minimumValueLabel: {
                Text(verbatim: "A")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            } maximumValueLabel: {
                Text(verbatim: "A")
                    .font(.title3)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .accessibilityLabel("文字大小")
            .accessibilityValue("\(tier.displayName)，\(percent)%")
            .listRowInsets(EdgeInsets(
                top: OneDayMetrics.spacingSM, leading: OneDayMetrics.spacingM,
                bottom: OneDayMetrics.spacingSM, trailing: OneDayMetrics.spacingM
            ))
        } header: {
            HStack {
                SettingsSectionHeader(L10n.string("文字大小"))
                Spacer()
                Text("\(percent)%")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .monospacedDigit()
            }
        } footer: {
            Text("调整聊天消息和思考过程的文字大小。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .listRowBackground(settingsRowSurface)
        .onAppear {
            lastIndex = ChatTextSizeTier.allCases.firstIndex(of: tier) ?? 0
        }
    }
}

// MARK: - App 图标行（OpenBot AppIconSection 同位）

/// 图标行：左当前图标缩略图＋「App 图标」＋右当前
/// 图标名＋箭头，点进独立选择页（app-icon-row.tsx
/// 的藏法：一行入口、选择页另开）。行按压发
/// impact(soft)（settings-content.tsx:218 的
/// SettingsRow 口径；触感与呈页同在 Button action（急修口径）

private struct AppearanceAppIconRowSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    private var currentIconName: String? { AppIconSelection.shared.currentName }
    @State private var showPicker = false

    var body: some View {
        Section {
            Button {
                Haptics.impact(.soft)
                showPicker = true
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Image(AppIconOption.option(forIconName: currentIconName).thumbAsset)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text("App 图标")
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                    Text(AppIconOption.option(forIconName: currentIconName).displayName)
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                    DisclosureChevron(font: .footnote.weight(.semibold))
                }
                .frame(minHeight: OneDayMetrics.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.settingsRow)
            .accessibilityIdentifier("appearance.iconRow")
            .navigationDestination(isPresented: $showPicker) {
                AppIconPickerView()
            }
        } header: {
            SettingsSectionHeader(L10n.string("其他"))
        }
        .listRowBackground(settingsRowSurface)
    }
}

// MARK: - 聊天配色

private struct ChatColorPreview: View {
    let theme: ChatTheme?
    @Environment(\.colorScheme) private var scheme
    @AppStorage(AppearanceStorageKeys.chatTheme) private var appliedID: String?
    @AppStorage(AppearanceStorageKeys.pageBackgroundStyle) private var storedStyle: String?
    @AppStorage(AppearanceStorageKeys.chatUserBubbleOverride) private var userBubble = -1
    @AppStorage(AppearanceStorageKeys.chatAIBubbleOverride) private var aiBubble = -1
    @AppStorage(AppearanceStorageKeys.chatTextColorOverride) private var userText = -1
    @AppStorage(AppearanceStorageKeys.chatAITextColorOverride) private var aiText = -1
    @AppStorage(AppearanceStorageKeys.chatBackgroundColorOverride) private var background = -1
    private var dark: Bool { scheme == .dark }

    var body: some View {
        let base = theme ?? ChatThemes.theme(forID: appliedID)
        let userFill = theme == nil ? appearanceHexValid(userBubble) : nil
        let aiFill = theme == nil ? appearanceHexValid(aiBubble) : nil
        let userInk = (theme == nil ? appearanceHexValid(userText) : nil) ?? userFill.map(WCAGContrast.automaticText(on:)) ?? base.bubbleText(dark: dark)
        let aiInk = (theme == nil ? appearanceHexValid(aiText) : nil) ?? aiFill.map(WCAGContrast.automaticText(on:))
        let style = PageBackgroundStyle.selection(storedStyle, themeID: appliedID)
        let paper = style.color(dark: dark, theme: base, custom: theme == nil ? appearanceHexValid(background) : nil)
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            Text("今天有哪些待办？")
                .padding(OneDayMetrics.spacingSM)
                .foregroundStyle(Color(hex: userInk))
                .background(Color(hex: userFill ?? base.bubbleFill(dark: dark)), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text("有两件，先看上午的安排。")
                .padding(OneDayMetrics.spacingSM)
                .foregroundStyle(aiInk.map { Color(hex: $0) } ?? DesignTokens.primaryText)
                .background(Color(hex: aiFill ?? base.aiCardFill(dark: dark)), in: RoundedRectangle(cornerRadius: 14))
        }
        .font(DesignTokens.chatMessage)
        .padding(OneDayMetrics.spacingM)
        .background(Color(hex: paper))
        .accessibilityElement(children: .combine)
    }
}

/// hex 整数合法性（-1/越界＝无覆盖）。
private func appearanceHexValid(_ raw: Int) -> UInt32? {
    (0...0xFFFFFF).contains(raw) ? UInt32(raw) : nil
}

/// Color → hex 整数（取色器写盘用；取不到分量回 nil）。
private func appearanceHex(of color: Color) -> UInt32? {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else {
        return nil
    }
    func byte(_ v: CGFloat) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
    return (byte(r) << 16) | (byte(g) << 8) | byte(b)
}

/// 仅“应用”会提交预览并清除现有覆盖。
private struct AppearanceThemePackSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var previewID: String?
    @State private var browsingFamily: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var systemScheme

    @AppStorage(AppearanceStorageKeys.appearanceMode)
    private var appearanceModeRaw = AppearanceMode.system.rawValue
    @AppStorage(AppearanceStorageKeys.chatTheme)
    private var chatThemeID: String?
    @AppStorage(AppearanceStorageKeys.chatAIBubbleOverride)
    private var aiBubbleOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatUserBubbleOverride)
    private var userBubbleOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatBackgroundColorOverride)
    private var bgColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatTextColorOverride)
    private var textColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatAITextColorOverride)
    private var aiTextColorOverrideRaw = -1

    private var isDark: Bool {
        switch AppearanceMode(rawValue: appearanceModeRaw) ?? .system {
        case .light: return false
        case .dark: return true
        case .system: return systemScheme == .dark
        }
    }

    private var hasAnyCustomOverride: Bool {
        aiBubbleOverrideRaw >= 0
            || userBubbleOverrideRaw >= 0
            || bgColorOverrideRaw >= 0
            || textColorOverrideRaw >= 0
            || aiTextColorOverrideRaw >= 0
    }

    var body: some View {
        Section {
            ChatColorPreview(theme: previewID.map { ChatThemes.theme(forID: $0) })
                .listRowInsets(EdgeInsets())
            VStack(alignment: .leading, spacing: 12) {
                Picker("主题", selection: Binding(
                    get: { family.name },
                    set: { browsingFamily = $0 }
                )) {
                    ForEach(ChatThemes.collections, id: \.name) { collection in
                        Text(L10n.string(collection.name)).tag(collection.name)
                    }
                }
                .pickerStyle(.segmented)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 120 : 82))], spacing: 12) {
                    ForEach(family.themes) { item in themeOption(item) }
                }
            }
            .padding(.vertical, 6)
            if let previewID {
                Button("应用并替换自定义颜色") { apply(previewID) }
                    .accessibilityIdentifier("appearance.applyTheme")
                Button("取消预览") { self.previewID = nil }
            }
            NavigationLink {
                List { AppearanceMessageColorSection() }
                    .navigationTitle("自定义聊天配色")
                    .navigationBarTitleDisplayMode(.inline)
            } label: { Text("自定义聊天配色") }
            .accessibilityIdentifier("appearance.customColors")
        } header: {
            HStack {
                SettingsSectionHeader(L10n.string("主题"))
                Spacer()
                Text(L10n.string(ChatThemes.theme(forID: chatThemeID).displayName))
                    .font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .listRowBackground(settingsRowSurface)
    }

    private var family: (name: String, themes: [ChatTheme]) {
        let applied = ChatThemes.theme(forID: chatThemeID)
        return ChatThemes.collections.first { group in
            if let browsingFamily { return group.name == browsingFamily }
            return group.themes.contains { $0.id == applied.id }
        } ?? ChatThemes.collections[0]
    }

    private func apply(_ id: String) {
        if hasAnyCustomOverride { resetAllCustomizations() }
        chatThemeID = id
        previewID = nil
    }

    private func themeOption(_ item: ChatTheme) -> some View {
        let selected = item.id == (previewID ?? ChatThemes.theme(forID: chatThemeID).id)
        return Button {
            Haptics.selection()
            if hasAnyCustomOverride { previewID = item.id }
            else { apply(item.id) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                VStack(spacing: 5) {
                    Capsule().fill(Color(hex: item.bubbleFill(dark: isDark)))
                        .frame(width: 34, height: 10).frame(maxWidth: .infinity, alignment: .trailing)
                    Capsule().fill(Color(hex: item.actionFill(dark: isDark)))
                        .frame(width: 25, height: 7).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(9)
                .background(Color(hex: item.chatBackground(dark: isDark)), in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(selected ? DesignTokens.accent : DesignTokens.separator, lineWidth: selected ? 2 : 0.5)
                }
                HStack(spacing: 3) {
                    Text(L10n.string(item.displayName))
                        .font(.footnote.weight(selected ? .semibold : .regular))
                    if selected { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(DesignTokens.accent) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.string(item.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("appearance.theme.\(item.id)")
    }

    private func resetAllCustomizations() {
        aiBubbleOverrideRaw = -1
        userBubbleOverrideRaw = -1
        bgColorOverrideRaw = -1
        textColorOverrideRaw = -1
        aiTextColorOverrideRaw = -1
    }
}

// MARK: - 消息颜色（323 接回：用户泡／AI 泡／背景／字色自定义覆盖）

/// 消息颜色段：每行＝名＋系统取色器＋「跟随主题」复位；自定义色优先于主题。
private struct AppearanceMessageColorSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.colorScheme) private var systemScheme

    @AppStorage(AppearanceStorageKeys.appearanceMode)
    private var appearanceModeRaw = AppearanceMode.system.rawValue
    @AppStorage(AppearanceStorageKeys.chatTheme)
    private var chatThemeID: String?
    @AppStorage(AppearanceStorageKeys.pageBackgroundStyle) private var storedStyle: String?
    @AppStorage(AppearanceStorageKeys.chatUserBubbleOverride)
    private var userBubbleOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatAIBubbleOverride)
    private var aiBubbleOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatBackgroundColorOverride)
    private var bgColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatTextColorOverride)
    private var textColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatAITextColorOverride)
    private var aiTextColorOverrideRaw = -1

    private var isDark: Bool {
        switch AppearanceMode(rawValue: appearanceModeRaw) ?? .system {
        case .light: return false
        case .dark: return true
        case .system: return systemScheme == .dark
        }
    }

    private var theme: ChatTheme {
        ChatThemes.theme(forID: chatThemeID)
    }

    private func bubble(user: Bool, dark: Bool) -> UInt32 {
        user ? (appearanceHexValid(userBubbleOverrideRaw) ?? theme.bubbleFill(dark: dark))
             : (appearanceHexValid(aiBubbleOverrideRaw) ?? theme.aiCardFill(dark: dark))
    }

    private func automaticText(user: Bool) -> UInt32 {
        if let custom = appearanceHexValid(user ? userBubbleOverrideRaw : aiBubbleOverrideRaw) {
            return WCAGContrast.automaticText(on: custom)
        }
        if user { return theme.bubbleText(dark: isDark) }
        return appearanceHex(of: Color(UIColor.label.resolvedColor(with: UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)))) ?? (isDark ? 0xFFFFFF : 0)
    }

    @ViewBuilder private func contrastWarning(user: Bool) -> some View {
        if let text = appearanceHexValid(user ? textColorOverrideRaw : aiTextColorOverrideRaw) {
            let light = WCAGContrast.ratio(hexForeground: text, hexBackground: bubble(user: user, dark: false)) < WCAGContrast.minimumBodyTextRatio
            let dark = WCAGContrast.ratio(hexForeground: text, hexBackground: bubble(user: user, dark: true)) < WCAGContrast.minimumBodyTextRatio
            if light || dark {
                let message = light && dark ? "文字在浅色和深色下都不易阅读。" : (light ? "文字在浅色下不易阅读。" : "文字在深色下不易阅读。")
                Label(L10n.string(message), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier(user ? "appearance.warning.user" : "appearance.warning.ai")
            }
        }
    }

    var body: some View {
        Section {
            ChatColorPreview(theme: nil)
                .listRowInsets(EdgeInsets())
        } header: { SettingsSectionHeader(L10n.string("预览")) }
        Section {
            colorRow(
                title: "用户气泡",
                raw: $userBubbleOverrideRaw,
                fallbackHex: isDark ? theme.bubbleDark : theme.bubbleLight
            )
            colorRow(
                title: "AI 气泡",
                raw: $aiBubbleOverrideRaw,
                fallbackHex: isDark ? theme.aiCardDark : theme.aiCardLight
            )
            colorRow(
                title: "聊天背景",
                raw: $bgColorOverrideRaw,
                fallbackHex: PageBackgroundStyle.selection(storedStyle, themeID: chatThemeID).color(dark: isDark, theme: theme),
                resetLabel: "恢复自动"
            )
            colorRow(
                title: "用户文字",
                raw: $textColorOverrideRaw,
                fallbackHex: automaticText(user: true), resetLabel: "恢复自动"
            )
            contrastWarning(user: true)
            colorRow(
                title: "AI 文字",
                raw: $aiTextColorOverrideRaw,
                fallbackHex: automaticText(user: false), resetLabel: "恢复自动"
            )
            contrastWarning(user: false)
        } header: {
            SettingsSectionHeader(L10n.string("消息颜色"))
        } footer: {
            Text("颜色更改即时生效。恢复自动后，文字会随气泡配色调整。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .listRowBackground(settingsRowSurface)
    }

    private func colorRow(
        title: String, raw: Binding<Int>, fallbackHex: UInt32, resetLabel: String = "跟随主题"
    ) -> some View {
        HStack {
            Text(L10n.string(title))
                .font(.body)
                .foregroundStyle(DesignTokens.primaryText)
            Spacer()
            if raw.wrappedValue >= 0 {
                Button(L10n.string(resetLabel)) {
                    Haptics.selection()
                    raw.wrappedValue = -1
                }
                .font(.subheadline)
                .foregroundStyle(DesignTokens.accent)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("appearance.reset.\(title)")
            }
            ColorPicker(
                "",
                selection: pickerBinding(raw: raw, fallbackHex: fallbackHex),
                supportsOpacity: false
            )
            .labelsHidden()
            .accessibilityLabel(L10n.string(title))
        }
    }

    private func pickerBinding(
        raw: Binding<Int>, fallbackHex: UInt32
    ) -> Binding<Color> {
        Binding(
            get: {
                Color(hex: appearanceHexValid(raw.wrappedValue) ?? fallbackHex)
            },
            set: { newValue in
                if let hex = appearanceHex(of: newValue) {
                    raw.wrappedValue = Int(hex)
                }
            }
        )
    }
}
