import OneDayDesign
import OneDayCore
import SwiftUI
import UIKit

/// The installed build is the source of truth for both settings and About.
enum OneDayVersionLabel {
    static var productName: String { L10n.string("有天") }

    static var full: String { "\(productName) \(hero)" }

    static var hero: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return L10n.string("版本未知")
        }
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return "v\(version)"
        }
        return "v\(version) (\(build))"
    }
}

/// 关于页展示主图标。构建产物中没有独立位图时，
/// 使用从同一母版生成的品牌图集。
enum AppIconBitmap {
    /// 与桌面图标同源的品牌图集名（普通 imageset，
    /// UIImage(named:) 稳定可取）
    static let brandAssetName = "BrandOneDay"

    static let image: UIImage? = {
        if let fromBundleIcons = imageFromBundleIcons() {
            return fromBundleIcons
        }
        if let branded = UIImage(named: brandAssetName) {
            return branded
        }
        return nil
    }()

    private static func imageFromBundleIcons() -> UIImage? {
        guard let icons = Bundle.main.infoDictionary?[
            "CFBundleIcons"
        ] as? [String: Any],
        let primary = icons["CFBundlePrimaryIcon"]
            as? [String: Any] else { return nil }
        if let files = primary["CFBundleIconFiles"]
            as? [String] {
            for name in files.reversed() {
                if let image = UIImage(named: name)
                    ?? UIImage(
                        contentsOfFile: Bundle.main
                            .bundlePath + "/\(name)@2x.png"
                    )
                    ?? UIImage(
                        contentsOfFile: Bundle.main
                            .bundlePath + "/\(name)@3x.png"
                    )
                    ?? UIImage(
                        contentsOfFile: Bundle.main
                            .bundlePath + "/\(name).png"
                    ) {
                    return image
                }
            }
        }
        // §489：单尺寸格式只写 CFBundleIconName 时，
        // 真机仍可能有 AppIcon60x60 loose；模拟器常无
        if primary["CFBundleIconName"] != nil {
            return UIImage(named: "AppIcon60x60")
                ?? UIImage(
                    contentsOfFile: Bundle.main.bundlePath
                        + "/AppIcon60x60@2x.png"
                )
                ?? UIImage(
                    contentsOfFile: Bundle.main.bundlePath
                        + "/AppIcon60x60@3x.png"
                )
        }
        return nil
    }
}

/// 主图标带底色，按展示尺寸裁切连续圆角。相邻的应用名由 VoiceOver 朗读。
struct AppIconView: View {
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        iconImage
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: cornerRadius,
                    style: .continuous
                )
            )
            .accessibilityHidden(true)
    }

    private var iconImage: Image {
        if let image = AppIconBitmap.image {
            Image(uiImage: image)
        } else {
            Image(AppIconBitmap.brandAssetName)
        }
    }
}

private func supportHeader(_ title: String) -> some View {
    SettingsSectionHeader(L10n.string(title))
}

private struct SupportRowLabel: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var external = false
    var brandAsset: String? = nil

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            if let brandAsset {
                Image(brandAsset)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            } else {
                SettingsRowIcon(symbol: symbol)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.string(title))
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                if let subtitle {
                    Text(L10n.string(subtitle))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            if external {
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }
}

@ViewBuilder
private func supportLink(
    _ title: String,
    symbol: String = "",
    url: String,
    brandAsset: String? = nil
) -> some View {
    if let destination = URL(string: url) {
        Link(destination: destination) {
            SupportRowLabel(symbol: symbol, title: title, external: true, brandAsset: brandAsset)
        }
    }
}

// MARK: - Support

struct HelpView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var feedbackHistory: [FeedbackHistoryEntry] = []
    @State private var resendingEntryIDs: Set<String> = []

    /// 未确认的状态变化（留底未读标记派生，与记录
    /// 节红点同源）：横幅只由此驱动，用户确认后同消
    private var unseenStatusChanges: [FeedbackStatusSync.Change] {
        feedbackHistory.filter(\.hasUnseenStatusChange).map {
            FeedbackStatusSync.Change(
                ticketID: $0.ticketID, newStatus: $0.lastStatus
            )
        }
    }

    var body: some View {
        List {
            contactSection
            statusChangeBannerSection
            troubleshootingSection
            if !feedbackHistory.isEmpty {
                feedbackHistorySection
            }
            communitySection
        }
        .settingsListLayout()
        .listRowSeparatorTint(DesignTokens.separator)
        .navigationTitle("支持")
        .modifier(SettingsDetailTitle())
        .onAppear {
            feedbackHistory = FeedbackHistoryStore.load()
        }
        .task {
            let outcome = await FeedbackStatusService.refresh(
                entries: FeedbackHistoryStore.load()
            )
            feedbackHistory = outcome.entries
        }
    }

    private var contactSection: some View {
        Section {
            NavigationLink(value: SettingsRoute.feedback(.bug)) {
                SupportRowLabel(
                    symbol: "exclamationmark.bubble",
                    title: "报告问题",
                    subtitle: "描述你遇到的问题，可附截图和诊断信息。"
                )
            }
            NavigationLink(value: SettingsRoute.feedback(.feature)) {
                SupportRowLabel(
                    symbol: "lightbulb",
                    title: "功能建议",
                    subtitle: "告诉我们你希望有天能做什么。"
                )
            }
            supportLink("邮件联系", url: "mailto:\(FeedbackEndpointConfig.supportEmail)", brandAsset: "BrandGmail")
        } header: {
            supportHeader("获取帮助")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var troubleshootingSection: some View {
        Section {
            NavigationLink {
                AppDiagnosticsView()
            } label: {
                SupportRowLabel(
                    symbol: "doc.text.magnifyingglass",
                    title: "App 诊断",
                    subtitle: "查看或导出本机的脱敏诊断报告。"
                )
            }
            NavigationLink {
                SupportFAQView()
            } label: {
                SupportRowLabel(symbol: "questionmark.circle", title: "常见问题")
            }
        } header: {
            supportHeader("自助排查")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var communitySection: some View {
        Section {
            supportLink("Telegram", url: "https://t.me/threedog03", brandAsset: "ChannelTelegram")
            supportLink("X", url: "https://x.com/inkroot001", brandAsset: "SupportXLogo")
            supportLink("GitHub Issues", url: "https://github.com/yyyyymmmmm/oneday-app/issues", brandAsset: "SupportGitHubLogo")
        } header: {
            supportHeader("社区")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    /// 状态变化横幅（降级送达面，2026-12-02 闭环最
    /// 小版）：通知条目全由服务端简报下发、本机存档
    /// 只留存桥条目、无本地落条入口（OverviewBridge-
    /// Store.absorbIntoArchive 只吸收服务端条目），
    /// 故不造平行通知系统——状态推进在此页顶横幅＋
    /// 记录节红点送达，用户点「知道了」确认后同消
    @ViewBuilder
    private var statusChangeBannerSection: some View {
        if !unseenStatusChanges.isEmpty {
            Section {
                ForEach(unseenStatusChanges, id: \.ticketID) { change in
                    HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(
                            symbol: change.newStatus == .fixed
                                ? "checkmark.circle" : "archivebox"
                        )
                        .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.newStatus == .fixed ? L10n.string("反馈已修复") : L10n.string("反馈已关闭"))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                            Text("\(change.ticketID) · \(change.newStatus.changeMessage)")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                }
                Button {
                    acknowledgeStatusChanges()
                } label: {
                    Text("知道了")
                        .font(.footnote.weight(.semibold))
                }
            } header: {
                supportHeader("反馈状态更新")
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    private func acknowledgeStatusChanges() {
        let acknowledged = FeedbackStatusSync.acknowledge(
            entries: feedbackHistory
        )
        feedbackHistory = acknowledged
        FeedbackHistoryStore.save(acknowledged)
    }

    /// 未确认送达条目的同 id 重发（2026-12-02 幂等）：
    /// 流转全在 FeedbackService（留底已由其 upsert 更
    /// 新），这里只回读留底刷新列表——重发确认后该行
    /// 换真工单号，仍未确认则保留重发钮
    private func resendFeedback(_ item: FeedbackHistoryEntry) async {
        resendingEntryIDs.insert(item.id)
        _ = await FeedbackService.resend(entry: item, appState: appState)
        resendingEntryIDs.remove(item.id)
        feedbackHistory = FeedbackHistoryStore.load()
    }

    private func statusBadgeColor(
        _ status: FeedbackTicketStatus
    ) -> Color {
        switch status {
        case .received: return DesignTokens.secondaryText
        case .fixed: return DesignTokens.successText
        case .closed: return DesignTokens.tertiaryText
        }
    }

    private var feedbackHistorySection: some View {
        Section {
            ForEach(feedbackHistory.prefix(5)) { item in
                HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: item.category.symbol)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.category.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                            Text(item.ticketID)
                                .font(.caption2.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(DesignTokens.cardSurface, in: Capsule())
                            if item.submissionState == .confirmed {
                                Text(item.lastStatus.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(statusBadgeColor(item.lastStatus))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(DesignTokens.cardSurface, in: Capsule())
                            } else {
                                // 未确认送达/确认中：送达状态
                                // 优先于工单状态（工单号还是
                                // 占位、状态无从谈起）
                                Text(item.submissionState.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(
                                        item.submissionState == .unconfirmed
                                            ? DesignTokens.danger
                                            : DesignTokens.secondaryText
                                    )
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(DesignTokens.cardSurface, in: Capsule())
                            }
                            Spacer(minLength: 0)
                            Text(item.submittedAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Text(item.excerpt)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(2)
                        if item.canResend {
                            HStack(spacing: 8) {
                                Button {
                                    Task { await resendFeedback(item) }
                                } label: {
                                    if resendingEntryIDs.contains(item.id) {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Text("一键重发")
                                            .font(.caption.weight(.semibold))
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(resendingEntryIDs.contains(item.id))
                                Text("用原提交编号重发，不会重复建单")
                                    .font(.caption2)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        } header: {
            HStack(spacing: 6) {
                supportHeader("最近提交记录")
                if !unseenStatusChanges.isEmpty {
                    Circle()
                        .fill(DesignTokens.danger)
                        .frame(width: 7, height: 7)
                    Text(L10n.format("%@ 条状态更新", unseenStatusChanges.count.formatted(.number.locale(AppLocale.uiLocale))))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DesignTokens.danger)
                        .textCase(nil)
                }
                Spacer(minLength: 0)
            }
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }
}

/// The help screen and chat read the same articles. Localize at the point of use
/// so changing the app language also updates previously opened articles.
enum AppUsageGuide {
    enum Topic: String, CaseIterable {
        case connection = "连接与登录"
        case chat = "对话与模型"
        case files = "文件与附件"
        case privacy = "隐私与数据"
    }

    struct Article: Identifiable {
        let id: String
        let topic: Topic
        let icon: String
        let question: String
        let answerKey: String
        var answer: String { L10n.string(answerKey) }
    }

    static let articles: [Article] = [
        Article(
            id: "add-server",
            topic: .connection,
            icon: "plus.circle",
            question: "怎么添加服务器？",
            answerKey: "打开「设置」→「服务器」，在「已保存的服务器」下点「添加服务器」。填写 Dashboard 地址并保存，再从列表选择这台服务器，用 Dashboard 账号和密码登录。"
        ),
        Article(
            id: "server-url",
            topic: .connection,
            icon: "server.rack",
            question: "服务器地址应该怎么填？",
            answerKey: "填写手机能访问的域名或 IP，例如 hermes.example.com 或 192.168.1.8:9119。默认使用 HTTPS。仅支持 HTTP 的服务器需写明 http://。"
        ),
        Article(
            id: "auth-mode",
            topic: .connection,
            icon: "person.crop.circle",
            question: "登录后还要填密钥吗？",
            answerKey: "不用。使用 Hermes Dashboard 的账号和密码登录后即可聊天。"
        ),
        Article(
            id: "no-reply",
            topic: .chat,
            icon: "sparkles",
            question: "连接成功了，但发消息没有回复怎么办？",
            answerKey: "先在「设置 → 模型与服务商」检查默认模型和服务商配置。然后前往「设置 → 服务器」测试连接。如果仍无回复，可在「支持」报告问题并附上诊断。"
        ),
        Article(
            id: "save-file",
            topic: .files,
            icon: "folder",
            question: "下载的文件保存在哪里？",
            answerKey: "在聊天或资源库打开文件，点「保存到“文件”」，选择文件夹并保存。之后可在 iPhone 的「文件」App 里打开该文件夹，或按文件名搜索。"
        ),
        Article(
            id: "device-access",
            topic: .privacy,
            icon: "hand.raised",
            question: "怎么开启设备权限？",
            answerKey: "打开「设置」→「设备权限」，选择定位、日历或提醒事项。点「系统权限」允许访问，再为天天开启读取。需要修改日历或提醒事项时，单独开启修改权限。"
        ),
        Article(
            id: "privacy-safe",
            topic: .privacy,
            icon: "lock.shield",
            question: "我的聊天记录和本机权限数据会被上传吗？",
            answerKey: "你发送的消息会传到当前连接的 Hermes 服务器。只有在你授权并开启读取后，询问日程、提醒或位置时，相关数据才可能随消息发送。你可以在「设置」→「设备权限」关闭读取。"
        ),
    ]

    /// Match a short, direct question only. Quoted material and attached
    /// documents are never used as search terms.
    static func article(for input: String) -> Article? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 320, !text.contains(where: \.isNewline),
              !text.hasPrefix("/"), !text.contains("://") else { return nil }
        let query = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                 locale: Locale(identifier: "en_US_POSIX"))
        if let exact = articles.first(where: {
            text == $0.question || text == L10n.string($0.question)
        }) { return exact }
        func contains(_ terms: [String]) -> Bool {
            terms.contains(where: query.contains)
        }
        guard !contains(["翻译", "翻譯", "代码", "程式碼", "示例", "脚本", "代码块", "写一个", "python",
                         "javascript", "curl ", "using ", "via ", "linux", "android", "windows"]) else { return nil }
        guard contains(["怎么", "如何", "哪里", "哪儿", "在哪", "怎样", "咋", "哪裡", "哪兒", "怎麼", "怎樣",
                        "哪了", "存哪", "哪找"])
            || ["how ", "where ", "comment ", "ou "].contains(where: query.hasPrefix)
        else { return nil }
        let id: String
        if query.range(of: #"(?:添加|新增|加)(?:一[个個台部])?新?(?:服务器|伺服器)|\badd (?:a |another |the )?(?:new )?server\b|\bajouter (?:un |le )?(?:nouveau )?serveur\b"#,
                       options: .regularExpression) != nil {
            id = "add-server"
        } else if contains(["权限", "權限", "授权", "授權", "permission", "autorisation", "access to"]),
                  contains(["设备", "設備", "裝置", "定位", "日历", "日曆", "行事曆", "提醒", "device", "location", "calendar",
                            "reminder", "appareil", "localisation", "calendrier", "rappels"]) {
            id = "device-access"
        } else if contains(["文件", "檔案", "附件", "file", "attachment", "fichier", "piece jointe"]),
                  contains(["保存", "下载", "下載", "儲存", "存到", "存哪", "save", "download", "enregistr", "telecharg"]) {
            id = "save-file"
        } else {
            return nil
        }
        return articles.first { $0.id == id }
    }

    static func modelContext(for question: String) -> String? {
        guard let article = article(for: question) else { return nil }
        return "[\(OneDayVersionLabel.productName) iOS · \(L10n.string("使用指南"))]\n\(article.answer)"
    }
}

private struct SupportFAQView: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var faqQuery = ""

    private var filteredFAQItems: [AppUsageGuide.Article] {
        let query = faqQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return AppUsageGuide.articles }
        return AppUsageGuide.articles.filter {
            L10n.string($0.question).localizedCaseInsensitiveContains(query)
                || $0.answer.localizedCaseInsensitiveContains(query)
                || L10n.string($0.topic.rawValue).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            let results = filteredFAQItems
            if results.isEmpty {
                ContentUnavailableView.search(text: faqQuery)
                    .listRowBackground(Color.clear)
            }
            ForEach(AppUsageGuide.Topic.allCases, id: \.self) { topic in
                let articles = results.filter { $0.topic == topic }
                if !articles.isEmpty {
                    Section {
                        ForEach(articles) { article in
                            NavigationLink {
                                articlePage(article)
                            } label: {
                                SupportRowLabel(symbol: article.icon, title: article.question)
                            }
                        }
                    } header: {
                        supportHeader(topic.rawValue)
                    }
                    .listRowBackground(settingsRowSurface)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }
            }

            Section {
                NavigationLink(value: SettingsRoute.feedback(.bug)) {
                    SupportRowLabel(symbol: "exclamationmark.bubble", title: "报告问题")
                }
            } header: {
                supportHeader("还需要帮助？")
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .listRowSeparatorTint(DesignTokens.separator)
        .searchable(text: $faqQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("搜索问题"))
        .navigationTitle("常见问题")
        .modifier(SettingsDetailTitle())
    }

    private func articlePage(_ article: AppUsageGuide.Article) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                Text(L10n.string(article.question))
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(article.answer)
                    .textSelection(.enabled)
            }
            .foregroundStyle(DesignTokens.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneDayMetrics.spacingL)
        }
        .background { ThemedPageBackground() }
        .navigationTitle("使用指南")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppDiagnosticsView: View {
    @Environment(AppState.self) private var appState
    @State private var report: String?
    @State private var shareItem: FileShareItem?
    @State private var exportFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                Text("报告在本机生成。分享前请先检查报告内容。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                if let report {
                    Text(report)
                        .font(.footnote.monospaced())
                        .foregroundStyle(DesignTokens.primaryText)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("support.diagnostics.report")
                } else {
                    ProgressView()
                        .accessibilityLabel("正在整理诊断信息…")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneDayMetrics.spacingL)
        }
        .background { ThemedPageBackground() }
        .navigationTitle("App 诊断")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    guard let report else { return }
                    do {
                        shareItem = try FileShareItem.write(
                            data: Data(report.utf8),
                            name: "hodie-app-diagnostics.txt"
                        )
                    } catch {
                        exportFailed = true
                    }
                } label: {
                    Label("导出诊断", systemImage: "square.and.arrow.up")
                }
                .disabled(report == nil)
            }
        }
        .task {
            guard report == nil else { return }
            let snapshot = FeedbackService.collectDiagnostics(appState: appState)
            report = FeedbackService.diagnosticsExportText(snapshot: snapshot)
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .alert("无法导出诊断", isPresented: $exportFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请稍后重试。")
        }
    }
}

// MARK: - About

struct AboutView: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var versionCopied = false

    var body: some View {
        List {
            Section {
                VStack(spacing: OneDayMetrics.spacingS) {
                    AppIconView(size: 64, cornerRadius: OneDayMetrics.radiusPreview)
                    Text(OneDayVersionLabel.productName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    Text("适用于自托管 Hermes Agent 的 iPhone 客户端。")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                    versionButton
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingM)
            }
            .listRowBackground(Color.clear)

            Section {
                supportLink("项目主页", url: "https://github.com/yyyyymmmmm/oneday-app", brandAsset: "SupportGitHubLogo")
                supportLink("发布记录", symbol: "clock.arrow.circlepath", url: "https://github.com/yyyyymmmmm/oneday-app/releases")
                NavigationLink(value: SettingsRoute.privacy) {
                    SupportRowLabel(symbol: "lock.shield", title: "隐私政策")
                }
                NavigationLink(value: SettingsRoute.terms) {
                    SupportRowLabel(symbol: "doc.text", title: "用户协议")
                }
            } header: {
                supportHeader("资源")
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                supportLink("Hermes Agent", symbol: "chevron.left.forwardslash.chevron.right", url: "https://github.com/NousResearch/hermes-agent")
            } header: {
                supportHeader("开源项目")
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .listRowSeparatorTint(DesignTokens.separator)
        .navigationTitle("关于")
        .modifier(SettingsDetailTitle())
        .task(id: versionCopied) {
            guard versionCopied else { return }
            do {
                try await Task.sleep(for: .seconds(1.6))
                versionCopied = false
            } catch {}
        }
    }

    private var versionButton: some View {
        Button {
            UIPasteboard.general.string = OneDayVersionLabel.full
            Haptics.success()
            versionCopied = true
        } label: {
            Label {
                Text(OneDayVersionLabel.hero)
                    .monospacedDigit()
            } icon: {
                Image(systemName: versionCopied ? "checkmark" : "doc.on.doc")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(versionCopied ? DesignTokens.successText : DesignTokens.secondaryText)
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(versionCopied ? Text("已复制") : Text("复制版本信息"))
        .accessibilityValue(Text(OneDayVersionLabel.hero))
        .accessibilityIdentifier("about.copyVersion")
    }
}

// MARK: - 法律文档页

/// 隐私政策与用户协议的章节和段落与 docs 中的中文文本对应。各语言从字符串目录读取。
struct LegalDocumentView: View {
    enum Kind: String, Identifiable {
        case privacy, terms

        var id: String { rawValue }

        var title: String {
            switch self {
            case .privacy: return L10n.string("隐私政策")
            case .terms: return L10n.string("用户协议")
            }
        }

        /// 章节（标题＋正文，正文段落以空行分隔）：
        /// 标题与正文都是中文源串，经本地化词条取词
        var sections: [(heading: String, body: String)] {
            switch self {
            case .privacy: return Self.privacySections
            case .terms: return Self.termsSections
            }
        }

        private static var privacySections: [(heading: String, body: String)] { [
            (
                L10n.string("运营方与联系方式"),
                L10n.string("有天 由知和数智（下称「我们」）开发并维护。本政策说明 有天 在你使用过程中如何处理、存储与保护信息。如有疑问或建议，可通过 App 内「设置 → 支持 → 报告问题」、发送邮件至 inkroot001@gmail.com，或访问官网 oneday.didichou.site/support 联系我们。")
            ),
            (
                L10n.string("核心原则：无账号、无追踪、数据归你所有"),
                L10n.string("有天 没有账号体系，不要求注册，也不建立与你个人身份绑定的云端档案；App 内不集成任何广告 SDK、跨应用追踪 SDK（不申请 IDFA）或静默统计分析 SDK。")
            ),
            (
                L10n.string("服务器地址与登录凭据"),
                L10n.string("为方便下次登录，本机会记住服务器地址和面板账号。密码保存在本机钥匙串中，仅用于登录你的 Hermes 服务器。我们无法读取你的密码，密码也不会同步到我们的服务器或第三方云服务。")
            ),
            (
                L10n.string("对话与文件只在你与你的服务器之间流转"),
                L10n.string("你的对话内容，以及你上传、智能体生成的文件，均在这台设备与你自己的 Hermes 服务器之间直接传输，不经过我们或任何第三方的中转。本地缓存仅保存在设备沙盒内，你可随时在设备与服务器上删除。")
            ),
            (
                L10n.string("设备权限：逐项授权、拒绝可用、按需调用"),
                L10n.string("日历、提醒事项、通讯录、照片、定位与媒体库等本机数据，仅在你逐项授予 iOS 系统权限并主动开启后才会被按需读取，不会回传给我们。麦克风与语音识别仅在语音输入时于本机完成；相机仅在你主动拍照时开启；面容 ID 仅用于本地本人确认。你可在「设置 → 设备权限」逐项管理天天对本机数据的访问，或在 iOS 系统设置中撤回系统权限。")
            ),
            (
                L10n.string("意见反馈（仅在你主动提交时发送）"),
                L10n.string("当你主动在 App 内使用「意见反馈」提交问题或建议时，你填写的描述、可选截图与联系方式，以及你主动勾选附带的脱敏诊断摘要（仅含 App 版本、系统版本、设备型号与已剔除网址及邮箱的诊断留痕，不含服务器地址、密钥或聊天正文，且支持提交前预览）会经 HTTPS 发送至我们的反馈接收服务，仅用于定位故障、回复咨询与改进产品。")
            ),
            (
                L10n.string("你配置的第三方服务"),
                L10n.string("你在自己的服务器或 App 中自行添加的模型服务商、MCP 连接器与消息渠道等第三方服务，由你自行提供地址与密钥；经这些服务处理的数据适用对应服务商的隐私政策，我们无法查看或控制。")
            ),
            (
                L10n.string("你的权利与数据管理"),
                L10n.string("你的数据完全保存在你的设备与你自己的 Hermes 服务器上。你可随时在「设置 → 服务器」断开连接以清除本机凭据，在「设置 → 设备权限」关闭天天对本机数据的访问，或卸载 App 以清除本机全部本地记录。如需删除已主动提交的意见反馈，请凭反馈编号发邮件至 inkroot001@gmail.com 联系我们。")
            ),
            (
                L10n.string("未成年人保护"),
                L10n.string("有天 面向能够自行部署与管理个人服务器的用户。未成年人应在监护人指导下使用；监护人如发现未成年人未经同意提交了反馈信息，请通过上方邮箱联系我们，我们将及时处理与删除。")
            ),
            (
                L10n.string("政策变更与生效"),
                L10n.string("本政策自 2026 年 11 月 30 日起生效，并与官网 oneday.didichou.site/privacy 保持同步。如我们变更信息处理方式，会先更新本页并注明新的生效日期；涉及重大变化时会在 App 内显著提示，更新后继续使用即视为接受变更后的政策。")
            ),
        ] }

        private static var termsSections: [(heading: String, body: String)] { [
            (
                L10n.string("服务定位与范围"),
                L10n.string("有天 是由知和数智开发的原生客户端软件，用于连接你自己部署或合法授权访问的 Hermes 服务（由 Nous Research 维护的开源项目）。有天 本身不提供托管云服务或模型算力：没有我们的服务器承接你的日常对话、文件或设备数据。")
            ),
            (
                L10n.string("自托管架构与责任边界"),
                L10n.string("服务器的部署、网络安全、HTTPS 证书、运行可用性与数据备份由你或你的服务器提供方负责。因服务器故障、配置不当、密钥泄露或第三方模型服务中断造成的服务不可用或数据损失，由你或相应服务提供方承担责任。")
            ),
            (
                L10n.string("AI 生成内容与操作确认"),
                L10n.string("智能体的回复由你配置的模型自动生成，可能存在不准确、过时或虚构情形，不构成医疗、法律、投资理财等专业建议，重要决定请自行核实。通过智能体执行的写入或高敏操作（如修改文件、创建日程/提醒、调用设备能力等）须由你在执行前确认，你对已确认执行的操作及其后果负责；请勿批准你不理解的操作。")
            ),
            (
                L10n.string("可接受使用规范"),
                L10n.string("你承诺遵守所在地适用法律法规，不利用 有天 从事违法违规、侵权或危害公共安全的活动，不未经授权攻击或干扰他人系统与服务，不恶意滥用意见反馈接口。")
            ),
            (
                L10n.string("知识产权与开源署名"),
                L10n.string("有天 客户端以开源形式发布于 GitHub 仓库，其使用与分发遵循仓库所附许可证。Hermes 为 Nous Research 维护的开源项目，权利归其权利人所有。本协议提及的其他第三方名称与标识归各自权利人所有，不表示隶属或背书关系。")
            ),
            (
                L10n.string("免责声明与责任限制"),
                L10n.string("在法律允许的最大范围内，有天 按「现状」和「现有」提供，我们不对软件完全无错误或无中断作出明示或默示保证；对于因使用或无法使用 有天 引起的间接、偶然或后果性损失，我们不承担责任。本条不排除依法不得排除的责任。")
            ),
            (
                L10n.string("终止与协议变更"),
                L10n.string("你可以随时停止使用、断开连接或卸载 有天，卸载客户端不会影响你自有服务器上的数据。我们更新协议时会同步更新本页与官网 oneday.didichou.site/terms 并注明新的生效日期；重大变更会在 App 内显著提示，更新后继续使用即视为接受。")
            ),
            (
                L10n.string("适用法律与联系方式"),
                L10n.string("本协议适用中华人民共和国法律（如你所在地法律对消费者享有不可放弃的强制性保护，从其规定），自 2026 年 11 月 30 日起生效。如有疑问，可发送邮件至 inkroot001@gmail.com 或访问 oneday.didichou.site/support 联系我们。")
            ),
        ] }
    }

    let kind: Kind

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("生效日期：2026 年 11 月 30 日")
                    .font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
                ForEach(Array(kind.sections.enumerated()), id: \.offset) { _, section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.heading).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(section.body).font(.body).textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(DesignTokens.pageBackground)
        .navigationTitle(kind.title)
        .modifier(SettingsDetailTitle())
    }


}
