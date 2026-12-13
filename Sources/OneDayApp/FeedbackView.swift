import MessageUI
import OneDayCore
import OneDayDesign
import PhotosUI
import SwiftUI
import UIKit

/// 大厂级原生「意见反馈」页（方案 A：应用内零跳出提交 → Cloudflare Worker，
/// 支持问题分类、截图附件、可预览的脱敏诊断包、提交成功回执与系统邮件/复制兜底）
struct FeedbackView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let initialCategory: FeedbackCategory
    var isPresentedModally: Bool = false

    @State private var category: FeedbackCategory
    @State private var message: String = ""
    @State private var contact: String = ""
    @State private var includeDiagnostics: Bool = true
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var attachedImages: [UIImage] = []
    @State private var showDiagnosticsPreview = false
    /// 诊断预览内容就绪旗：诊断预览 sheet 里嵌了一个 NavigationStack＋
    /// 内层 .sheet（FileShareSheet），而 blurScaleSheet 的 overlay 会在
    /// body 求值时就把内容闭包调出来——推页过渡期内构造这套嵌套导航
    /// 会顶坏外层 NavigationStack 的 boundPathChange（反馈单点闪退根因，
    /// 2026-12-06 探针二分定因：占位目的页不崩、裸 body 不崩、只停 .sheet
    /// 仍崩，唯独体里这套嵌套导航＋内层 sheet 是推页时仍在求值的导航件）。
    /// 内容只在出现后才挂，推页时体里是空视图；打开／关闭预览不受影响。
    @State private var diagnosticsPreviewReady = false
    @State private var diagnosticsSnapshot: FeedbackDiagnosticSnapshot?

    @State private var isSubmitting = false
    @State private var submittedTicketID: String?
    @State private var ticketCopied = false
    @State private var fallbackReason: String?
    /// 已发出但未确认送达（2026-12-02 幂等）：与明确
    /// 失败分开呈现——不是没发出去，是回执没回来
    @State private var unconfirmedNotice: String?
    @State private var reportCopied = false
    @State private var showMailComposer = false
    @State private var diagnosticsShareItem: FileShareItem?

    @FocusState private var focusedField: Field?

    private enum Field {
        case message, contact
    }

    private let maxMessageLength = 2000
    private let maxScreenshots = 3

    init(
        initialCategory: FeedbackCategory = .bug,
        isPresentedModally: Bool = false
    ) {
        self.initialCategory = initialCategory
        self.isPresentedModally = isPresentedModally
        self._category = State(initialValue: initialCategory)
    }

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        trimmedMessage.count >= 4 && !isSubmitting
    }

    var body: some View {
        Group {
            if let ticketID = submittedTicketID {
                successStateView(ticketID: ticketID)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.96))
                    )
            } else {
                composerView
            }
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .navigationTitle("意见反馈")
        .modifier(SettingsDetailTitle())
        .toolbar {
            if isPresentedModally {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        Haptics.light()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            if diagnosticsSnapshot == nil {
                diagnosticsSnapshot = FeedbackService.collectDiagnostics(appState: appState)
            }
            // 推页冲刷已完成，此时再挂诊断预览内容才安全（见上旗注释）。
            diagnosticsPreviewReady = true
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            Task { await loadPickedPhotos(newItems) }
        }
        .sheet(isPresented: $showDiagnosticsPreview) {
            if diagnosticsPreviewReady {
                diagnosticsPreviewSheet
            }
        }
        .sheet(isPresented: $showMailComposer) {
            FeedbackMailComposer(
                recipient: FeedbackEndpointConfig.supportEmail,
                subject: "【\(L10n.string("有天反馈"))】\(category.title)",
                body: FeedbackService.buildPlainTextReport(
                    category: category,
                    message: message,
                    contact: contact,
                    diagnostics: includeDiagnostics ? diagnosticsSnapshot : nil,
                    includesDiagnosticFiles: includeDiagnostics,
                    omittedDiagnosticFilenames: includeDiagnostics
                        ? FeedbackService.collectDiagnosticPackage()
                            .omittedFilenames
                        : []
                ),
                attachments: mailAttachments()
            )
        }
        .animation(
            MotionTokens.resolved(MotionTokens.liquidSpring, reduceMotion: reduceMotion),
            value: submittedTicketID
        )
    }

    // MARK: - 表单主界面

    private var composerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                descriptionSection
                categorySection
                screenshotsSection
                contactSection
                diagnosticsSection

                if let unconfirmedNotice {
                    SettingsInlineBanner(
                        symbol: "paperplane.circle.fill",
                        message: unconfirmedNotice,
                        tone: .neutral
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let fallbackReason {
                    fallbackCard(reason: fallbackReason)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            submitBar
        }
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("反馈类型")
            Picker("反馈类型", selection: $category) {
                ForEach(FeedbackCategory.allCases) { item in
                    Label(item.title, systemImage: item.symbol).tag(item)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 14))
            .odSensoryFeedback(.selection, trigger: category)
        }
    }

    private var descriptionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("问题描述或建议")
                Spacer()
                Text("\(message.count)/\(maxMessageLength)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(
                        message.count >= maxMessageLength ? DesignTokens.danger : DesignTokens.tertiaryText
                    )
            }

            ZStack(alignment: .topLeading) {
                if message.isEmpty {
                    Text(category.placeholder)
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $message)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 132, maxHeight: 220)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .focused($focusedField, equals: .message)
                    .onChange(of: message) { _, newValue in
                        if newValue.count > maxMessageLength {
                            message = String(newValue.prefix(maxMessageLength))
                        }
                        if fallbackReason != nil {
                            fallbackReason = nil
                        }
                        if unconfirmedNotice != nil {
                            unconfirmedNotice = nil
                        }
                    }
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        focusedField == .message ? DesignTokens.accent.opacity(0.45) : DesignTokens.separator,
                        lineWidth: focusedField == .message ? 1.25 : 0.75
                    )
            }
        }
    }

    private var screenshotsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("截图附件（选填）")
                Spacer()
                Text("\(attachedImages.count)/\(maxScreenshots)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DesignTokens.secondaryText)
            }

            HStack(spacing: 12) {
                ForEach(Array(attachedImages.enumerated()), id: \.offset) { index, image in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 78, height: 78)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
                            }

                        Button {
                            Haptics.light()
                            withAnimation(
                                MotionTokens.resolved(.snappy(duration: 0.2), reduceMotion: reduceMotion)
                            ) {
                                attachedImages.remove(at: index)
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(DesignTokens.cardTitle)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(DesignTokens.highlightWhite, DesignTokens.scrimBlack.opacity(0.68))
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .offset(x: 8, y: -8)
                        .accessibilityLabel("移除第 \(index + 1) 张截图")
                    }
                }

                if attachedImages.count < maxScreenshots {
                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: maxScreenshots - attachedImages.count,
                        matching: .images
                    ) {
                        VStack(spacing: 5) {
                            Image(systemName: "photo.badge.plus")
                                .font(DesignTokens.cardTitle)
                                .foregroundStyle(DesignTokens.accent)
                            Text("添加截图")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        .frame(width: 78, height: 78)
                        .background(
                            DesignTokens.pageBackground,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    DesignTokens.tertiaryText.opacity(0.35),
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var contactSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("联系方式（选填）")
            HStack(spacing: 10) {
                Image(systemName: "envelope")
                    .font(DesignTokens.calloutText)
                    .foregroundStyle(DesignTokens.tertiaryText)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                TextField("邮箱或微信号，方便修复后回访你", text: $contact)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .contact)
                if !contact.isEmpty {
                    Button {
                        contact = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(DesignTokens.tertiaryText)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除联系方式")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        focusedField == .contact ? DesignTokens.accent.opacity(0.45) : DesignTokens.separator,
                        lineWidth: focusedField == .contact ? 1.25 : 0.75
                    )
            }
        }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("隐私与诊断")
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $includeDiagnostics) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("附带脱敏诊断摘要")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("仅包含版本号、机型、iOS 版本、脱敏诊断留痕与崩溃报告全文，绝不包含服务器地址、密钥或聊天内容。")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(DesignTokens.accent)
                .onChange(of: includeDiagnostics) { _, _ in
                    Haptics.selection()
                }

                if includeDiagnostics {
                    Divider()
                    Button {
                        Haptics.selection()
                        diagnosticsSnapshot = FeedbackService.collectDiagnostics(appState: appState)
                        showDiagnosticsPreview = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.caption.weight(.semibold))
                            Text("预览将要发送的脱敏诊断内容")
                                .font(.footnote.weight(.medium))
                            Spacer()
                            DisclosureChevron(font: .caption2.weight(.semibold))
                        }
                        .foregroundStyle(DesignTokens.accent)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
            }
        }
    }

    private func fallbackCard(reason: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsInlineBanner(
                symbol: "exclamationmark.triangle.fill",
                message: reason,
                tone: .warning
            )

            HStack(spacing: 10) {
                if MFMailComposeViewController.canSendMail() {
                    Button {
                        Haptics.selection()
                        showMailComposer = true
                    } label: {
                        Label("系统邮件发送", systemImage: "envelope.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(DesignTokens.onAccent)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 42)
                            .background(DesignTokens.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    let report = FeedbackService.buildPlainTextReport(
                        category: category,
                        message: message,
                        contact: contact,
                        diagnostics: includeDiagnostics ? diagnosticsSnapshot : nil
                    )
                    UIPasteboard.general.string = report
                    Haptics.success()
                    reportCopied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.8))
                        reportCopied = false
                    }
                } label: {
                    Label(
                        L10n.string(reportCopied ? "已复制报告" : "复制脱敏报告"),
                        systemImage: reportCopied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(reportCopied ? DesignTokens.successText : DesignTokens.primaryText)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 42)
                    .background(
                        DesignTokens.cardSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }

            Link(destination: FeedbackEndpointConfig.githubIssuesURL) {
                HStack(spacing: 6) {
                    Text("或前往 GitHub Issues 公开提交")
                        .font(.footnote.weight(.medium))
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(DesignTokens.accent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 36)
            }
        }
        .padding(14)
        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DesignTokens.warning.opacity(0.3), lineWidth: 1)
        }
    }

    private var submitBar: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 6) {
                SettingsPrimaryCapsuleButton(
                    title: L10n.string(isSubmitting ? "正在提交…" : "提交反馈"),
                    symbol: isSubmitting ? nil : "paperplane.fill",
                    isLoading: isSubmitting,
                    isDisabled: !canSubmit
                ) {
                    focusedField = nil
                    Task { await submitFeedback() }
                }
                if trimmedMessage.count > 0 && trimmedMessage.count < 4 {
                    Text("请至少输入 4 个字以描述你的问题或建议")
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(DesignTokens.pageBackground)
        }
    }

    // MARK: - 提交成功庆贺页

    private func successStateView(ticketID: String) -> some View {
        VStack(spacing: 20) {
            Spacer(minLength: 24)

            ZStack {
                Circle()
                    .fill(DesignTokens.success.opacity(0.14))
                    .frame(width: 96, height: 96)
                Image(systemName: "checkmark.circle.fill")
                    .font(DesignTokens.largeTitleBase)
                    .foregroundStyle(DesignTokens.success)
            }
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("已收到你的反馈")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text("感谢你花时间帮助 有天 变得更好。每一条反馈我们都会认真阅读并跟进处理。")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
            }

            Button {
                UIPasteboard.general.string = ticketID
                Haptics.success()
                ticketCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    ticketCopied = false
                }
            } label: {
                HStack(spacing: 8) {
                    Text("反馈编号")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                    Text(ticketID)
                        .font(.subheadline.weight(.semibold).monospaced())
                        .foregroundStyle(DesignTokens.primaryText)
                    Image(systemName: ticketCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ticketCopied ? DesignTokens.successText : DesignTokens.accent)
                        .contentTransition(.symbolEffect(.replace))
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(DesignTokens.pageBackground, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(DesignTokens.separator, lineWidth: 0.75)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 24)

            SettingsPrimaryCapsuleButton(title: L10n.string("完成")) {
                Haptics.light()
                dismiss()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 脱敏诊断预览 Sheet

    private var diagnosticsPreviewSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsInlineBanner(
                        symbol: "lock.shield.fill",
                        message: L10n.string("以下信息已经过自动脱敏处理，不含你的服务器网址、密码、API 密钥或任何聊天正文。"),
                        tone: .healthy
                    )

                    Text(diagnosticsSnapshot?.formattedPlainText ?? L10n.string("正在整理诊断信息…"))
                        .font(.footnote.monospaced())
                        .foregroundStyle(DesignTokens.primaryText)
                        .textSelection(.enabled)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            DesignTokens.pageBackground,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
                        }
                }
                .padding(16)
            }
            .background(DesignTokens.pageBackground.ignoresSafeArea())
            .navigationTitle("脱敏诊断预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // 2026-12-02：预览不再只有屏上摘要可
                    // 划选复制——摘要＋全部附件全文写成
                    // 文件走系统分享，用户提交前就能把
                    // 将要发出的全部内容完整带走核对
                    Button {
                        let text = FeedbackService.diagnosticsExportText(
                            snapshot: diagnosticsSnapshot
                        )
                        diagnosticsShareItem = try? FileShareItem.write(
                            data: Data(text.utf8),
                            name: "feedback-diagnostics.txt"
                        )
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出完整诊断")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showDiagnosticsPreview = false }
                }
            }
            .sheet(item: $diagnosticsShareItem) { item in
                FileShareSheet(url: item.url)
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 邮件兜底附件：截图＋（附诊断时）诊断全文文件
    /// （text/plain，与 Worker 提交同一批附件同源）
    private func mailAttachments() -> [FeedbackImageAttachment] {
        var attachments = FeedbackService.encodeScreenshots(attachedImages)
        if includeDiagnostics {
            attachments.append(contentsOf: FeedbackService
                .collectDiagnosticPackage().files
                .map {
                    FeedbackImageAttachment(
                        filename: $0.filename,
                        mimeType: "text/plain",
                        base64Data: $0.base64Data
                    )
                })
        }
        return attachments
    }

    // MARK: - 辅助方法

    private func sectionTitle(_ text: String) -> some View {
        Text(L10n.string(text))
            .font(.footnote.weight(.semibold))
            .foregroundStyle(DesignTokens.secondaryText)
            .padding(.leading, 4)
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        var loaded: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                loaded.append(image)
            }
        }
        if !loaded.isEmpty {
            Haptics.selection()
            withAnimation(
                MotionTokens.resolved(.snappy(duration: 0.22), reduceMotion: reduceMotion)
            ) {
                let remaining = max(0, maxScreenshots - attachedImages.count)
                attachedImages.append(contentsOf: loaded.prefix(remaining))
            }
        }
        selectedPhotoItems = []
    }

    private func submitFeedback() async {
        guard canSubmit else { return }
        isSubmitting = true
        fallbackReason = nil
        unconfirmedNotice = nil
        let result = await FeedbackService.submit(
            category: category,
            message: message,
            contact: contact,
            includeDiagnostics: includeDiagnostics,
            screenshots: attachedImages,
            appState: appState
        )
        isSubmitting = false

        switch result {
        case .submitted(let ticketID):
            Haptics.success()
            withAnimation(
                MotionTokens.resolved(MotionTokens.liquidSpring, reduceMotion: reduceMotion)
            ) {
                submittedTicketID = ticketID
            }
        case .unconfirmed:
            // 不报失败：已存进提交记录，联网后打开帮助
            // 页会自动对账确认，也可在记录里一键重发
            Haptics.warning()
            withAnimation(
                MotionTokens.resolved(.snappy(duration: 0.24), reduceMotion: reduceMotion)
            ) {
                unconfirmedNotice = L10n.string("已提交，但网络异常，暂时没能确认服务器是否收到。已保存到「设置 → 帮助 → 最近提交记录」：联网后会自动确认，也可以一键重发——重复提交不会产生两张工单。")
            }
        case .fallbackRequired(let reason):
            Haptics.warning()
            withAnimation(
                MotionTokens.resolved(.snappy(duration: 0.24), reduceMotion: reduceMotion)
            ) {
                fallbackReason = reason
            }
        }
    }
}

// MARK: - 系统邮件兜底桥接

private struct FeedbackMailComposer: UIViewControllerRepresentable {
    let recipient: String
    let subject: String
    let body: String
    let attachments: [FeedbackImageAttachment]

    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(dismiss: dismiss)
    }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        if !recipient.isEmpty {
            controller.setToRecipients([recipient])
        }
        controller.setSubject(subject)
        controller.setMessageBody(body, isHTML: false)
        for item in attachments {
            if let data = Data(base64Encoded: item.base64Data) {
                controller.addAttachmentData(data, mimeType: item.mimeType, fileName: item.filename)
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let dismiss: DismissAction

        init(dismiss: DismissAction) {
            self.dismiss = dismiss
        }

        func mailComposeController(
            _ controller: MFMailComposeViewController,
            didFinishWith result: MFMailComposeResult,
            error: Error?
        ) {
            dismiss()
        }
    }
}
