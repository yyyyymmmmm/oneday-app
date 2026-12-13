import OneDayCore
import OneDayDesign
import SwiftUI

/// 枢纽页身份段：人设散文＋编辑＋SOUL/记忆双卡。
/// 页头已有大名／状态／模型／头像，段内不再重复
/// 名卡（用户标注「图二」红框即旧 headerRow）。
struct HubIdentitySection: View {
    let store: AgentHubStore
    @Environment(AppState.self) private var appState
    @State private var fields: [String: String] = [:]


    var body: some View {
        if store.identityFailed {
            ContentUnavailableView {
                Label("人设没读出来，可能是网络或服务暂时没响应", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DesignTokens.pageText)
            } description: {
                Text("请稍后再试。")
                    .foregroundStyle(DesignTokens.pageHint)
            } actions: {
                Button("重试") {
                    Task { await store.loadIdentityIfNeeded() }
                }
                .buttonStyle(.bordered)
                .tint(DesignTokens.accent)
                .foregroundStyle(DesignTokens.pageText)
            }
        } else if let sections = store.soulSections {
            let presentation = SoulPresentationBuilder.build(
                from: sections, displayName: store.displayName
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    NavigationLink {
                        HubMarkdownFile(path: "IDENTITY.md")
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(fields["name"] ?? store.displayName).font(.title2.bold())
                                    .foregroundStyle(DesignTokens.pageText)
                                if let intro = fields["vibe"] ?? fields["character"] ?? presentation.introParagraphs.first {
                                    Text(MemoryEntryPresentation.cleanedPlainText(intro))
                                        .font(.footnote).foregroundStyle(DesignTokens.pageHint).lineLimit(3)
                                }
                            }
                            Spacer()
                            if let emoji = fields["emoji"] {
                                Text(emoji).font(.title3).frame(width: 44, height: 44)
                                    .background(DesignTokens.settingsSurface, in: Circle())
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hub.identityProfile")
                    .padding(.horizontal, OneDayMetrics.hubGutter)
                    .padding(.top, OneDayMetrics.spacingS)
                    if let style = fields["vibe"] ?? presentation.styleParagraphs.first {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("风格").font(.caption).foregroundStyle(DesignTokens.pageHint)
                            Text(MemoryEntryPresentation.cleanedPlainText(style))
                                .font(.body).foregroundStyle(DesignTokens.pageText).lineLimit(4)
                        }.padding(.horizontal, OneDayMetrics.hubGutter).padding(.top, 10)
                    }
                    editRow
                    cardsRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: appState.config?.baseString) {
                fields = [:]
                if let bytes = try? await appState.performAdmin({ client, config in
                    try await client.fileData(config: config, path: "IDENTITY.md")
                }), !Task.isCancelled {
                    fields = SoulSectionParser.identityFields(String(decoding: bytes, as: UTF8.self))
                }
            }
        } else {
            ProgressView()
                .tint(DesignTokens.pageHint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 全宽编辑钮与人设卡片共享当前主题，保存和确认在编辑页完成。
    private var editRow: some View {
        NavigationLink {
            SoulEditorView(store: store)
        } label: {
            HStack(spacing: OneDayMetrics.spacingXS) {
                Image(systemName: "pencil")
                Text("编辑")
            }
            // §500：编辑钮字 17 semibold → 15 semi-
            // bold（量测实测参照 ≈15 semibold）
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(DesignTokens.settingsText)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(DesignTokens.settingsSurface, in: Capsule())
        }
        .buttonStyle(.odPressable)
        .padding(.horizontal, OneDayMetrics.hubGutter)
        .padding(.top, OneDayMetrics.spacingM)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    /// 双卡并列：SOUL＝核心人设全文，记忆＝长期记忆。
    /// 副题不再抄 Muse「请谨慎访问」——产品自有文案。
    private var cardsRow: some View {
        HStack(spacing: OneDayMetrics.spacingM) {
            NavigationLink {
                HubSoulDetailView(store: store)
            } label: {
                identityCard(
                    title: "人设",
                    subtitle: "核心人设",
                    date: store.soulDocument?.updatedAt,
                    glyph: "heart.fill",
                    prominent: true
                )
            }
            .buttonStyle(.odPressable)

            NavigationLink {
                MemoryView()
            } label: {
                identityCard(
                    title: "记忆",
                    subtitle: "长期记忆",
                    date: nil,
                    glyph: "text.bubble.fill",
                    prominent: false
                )
            }
            .buttonStyle(.odPressable)
        }
        .padding(.horizontal, OneDayMetrics.hubGutter)
        .padding(.top, OneDayMetrics.spacingS)
        .padding(.bottom, OneDayMetrics.spacingM)
    }

    private func identityCard(
        title: String, subtitle: String, date: Date?,
        glyph: String, prominent: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            Text(L10n.string(title))
                .font(.title)
                .fontWeight(.bold)
                .foregroundStyle(prominent ? DesignTokens.onAccent : DesignTokens.settingsText)
            Text(L10n.string(subtitle))
                .font(.caption)
                .foregroundStyle(prominent ? DesignTokens.onAccent : DesignTokens.settingsHint)
            Spacer()
            HStack(alignment: .bottom) {
                if let date {
                    Text(Self.cardDate(date))
                        .font(.footnote)
                        .foregroundStyle(prominent ? DesignTokens.onAccent : DesignTokens.settingsHint)
                }
                Spacer()
                Image(systemName: glyph)
                    .font(.system(size: FrameworkIcon.identityGlyphSize, weight: .regular))
                    .foregroundStyle(prominent ? DesignTokens.onAccent : DesignTokens.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(OneDayMetrics.spacingSM)
        .frame(maxWidth: .infinity)
        // §155（准入四问④）：最小高自适应——大字号时卡
        // 随内容长高不裁字（定高在大字号档装不下三行
        // 文本）；§222 常态高 128→150 对基准量测
        .frame(minHeight: 120)
        .background(
            prominent ? DesignTokens.accent : DesignTokens.settingsSurface,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
        )
    }

    /// 卡面日期口径（§449.8 对 Muse 参照帧采样）：
    /// MM.DD.YY（如 11.24.26）——日期是文件的更新
    /// 日期、服务端真值（SOUL＝soulDocument.
    /// updatedAt，解码键表 §449.8 补 camelCase 后
    /// 可达）；记忆卡服务端暂无文件日期字段（GET
    /// /api/memory 只给计数），date 恒 nil 省略、
    /// 待服务端补字段后接线，不编造
    private static func cardDate(_ date: Date) -> String {
        SharedFormatterPool.shared.formatCardDate(date)
    }

}

/// SOUL 全文详情（SOUL 卡点按落点，规格 #41）：只读
/// 呈现解析前的全文；编辑走身份段的编辑钮（人设编辑
/// 面 SoulEditorView）
struct HubSoulDetailView: View {
    let store: AgentHubStore

    var body: some View {
        ScrollView {
            MarkdownText(store.soulDocument?.content ?? "", textSurface: .page)
                .font(.body)
                .foregroundStyle(DesignTokens.pageText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(OneDayMetrics.pageGutter)
        }
        .background(DesignTokens.pageBackground)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("SOUL.md")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 正文按原文渲染，重载时从工作区重新读取。
struct HubMarkdownFile: View {
    let path: String
    @Environment(AppState.self) private var appState
    @State private var content: String?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let content { MarkdownText(content, textSurface: .page).frame(maxWidth: .infinity, alignment: .leading) }
            else if let error { Text(error).foregroundStyle(DesignTokens.danger) }
            else { ProgressView() }
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .foregroundStyle(DesignTokens.pageText)
        .tint(DesignTokens.accent)
        .background(DesignTokens.pageBackground)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(path)
        .task(id: path) { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        do {
            let data = try await appState.performAdmin { client, config in
                try await client.fileData(config: config, path: path)
            }
            content = String(decoding: data, as: UTF8.self)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
