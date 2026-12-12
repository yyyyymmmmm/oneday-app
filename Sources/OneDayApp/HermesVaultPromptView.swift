import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// Only trusted server requests reach this sheet. The caller owns delivery, expiry and dismissal.
struct HermesVaultPromptView: View {
    let request: HermesVaultRequest
    let onAnswer: (String) -> Void

    var body: some View {
        VaultPromptForm(request: request, onAnswer: onAnswer)
            // A replacement request must never inherit the previous form's text or focus.
            .id([request.id, request.sessionID, request.method, request.origin, request.site,
                 request.backend, request.displayName, request.hint] as [String?])
            .interactiveDismissDisabled()
            .presentationBackground(DesignTokens.pageBackground)
    }
}

private struct VaultPromptForm: View {
    let request: HermesVaultRequest
    let onAnswer: (String) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @FocusState private var focus: Field?
    @State private var identifier = ""
    @State private var secret = ""
    @State private var answered = false
    @State private var encodingFailed = false

    private enum Field: Hashable { case identifier, secret }

    private enum Kind: String {
        case unlock = "vault.unlock_prompt"
        case saveLogin = "vault.save_login"
        case code = "vault.code"

        var title: String {
            switch self {
            case .unlock: L10n.string("解锁密码管理器")
            case .saveLogin: L10n.string("保存网站登录信息")
            case .code: L10n.string("输入一次性验证码")
            }
        }

        var explanation: String {
            switch self {
            case .unlock:
                L10n.string("主密码将发送给当前 Hermes 服务器，用于在本次会话中解锁下方的密码管理器。")
            case .saveLogin:
                L10n.string("Hermes 将保存此网站的账号和密码，并尝试填入登录页。账号可能出现在工具结果中。")
            case .code:
                L10n.string("Hermes 将把验证码填入下方网站的验证页面。仅在你发起了这次验证时继续。")
            }
        }

        var fieldTitle: String {
            switch self {
            case .unlock: L10n.string("主密码")
            case .saveLogin: L10n.string("密码")
            case .code: L10n.string("验证码")
            }
        }

        var action: String {
            switch self {
            case .unlock: L10n.string("解锁")
            case .saveLogin: L10n.string("保存并填入")
            case .code: L10n.string("提交验证码")
            }
        }
    }

    /// Keep the original destination in view. A display name or hint cannot replace a missing host.
    private var kind: Kind? {
        guard let kind = Kind(rawValue: request.method),
              !request.id.isEmpty, !request.sessionID.isEmpty else { return nil }
        switch kind {
        case .unlock:
            guard let backend = request.backend, !backend.isEmpty else { return nil }
        case .saveLogin:
            guard let site = request.site, !site.isEmpty, let origin = request.origin,
                  let url = URLComponents(string: origin),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil,
                  let separator = origin.range(of: "://") else { return nil }
            let authority = origin[separator.upperBound...].dropLast(origin.hasSuffix("/") ? 1 : 0)
            guard String(authority).caseInsensitiveCompare(site) == .orderedSame else { return nil }
        case .code:
            guard let site = request.site, !site.isEmpty else { return nil }
        }
        return kind
    }

    private var mayEnter: Bool {
        scenePhase == .active && !isSceneCaptured && !answered && !encodingFailed
    }

    private var trimmedIdentifier: String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var code: String {
        secret.filter { !$0.isWhitespace && $0 != "-" }
    }

    private func canSubmit(_ kind: Kind) -> Bool {
        guard mayEnter else { return false }
        switch kind {
        case .unlock: return !secret.isEmpty
        case .saveLogin: return !trimmedIdentifier.isEmpty && !secret.isEmpty
        case .code: return !code.isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if scenePhase != .active || isSceneCaptured {
                    ContentUnavailableView(
                        "凭证内容已隐藏", systemImage: "eye.slash",
                        description: Text("请回到有天，并停止录屏或屏幕共享后再继续。")
                    )
                } else if answered {
                    ProgressView()
                } else if let kind, !encodingFailed {
                    form(kind)
                } else {
                    ContentUnavailableView(
                        "无法核实请求", systemImage: "exclamationmark.shield",
                        description: Text("请拒绝此请求，核对网站和服务器后重试。")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DesignTokens.pageBackground)
            .navigationTitle("凭证请求")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("拒绝") { finish("") }
                        .disabled(answered || scenePhase != .active)
                        .accessibilityIdentifier("vault.prompt.decline")
                }
            }
        }
        .tint(DesignTokens.accent)
        .privacySensitive()
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { clearInput() }
        }
        .onChange(of: isSceneCaptured) { _, captured in
            if captured { clearInput() }
        }
        .onDisappear { clearInput() }
    }

    private func form(_ kind: Kind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                Label(kind.title, systemImage: kind == .code ? "lock.shield" : "key.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(DesignTokens.pageText)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    switch kind {
                    case .unlock:
                        if let name = request.displayName, !name.isEmpty, name != request.backend {
                            destination("密码管理器", value: name)
                        }
                        destination("服务标识", value: request.backend)
                    case .saveLogin:
                        destination("登录来源", value: request.origin)
                        destination("网站", value: request.site)
                    case .code:
                        destination("网站", value: request.site)
                        destination("验证提示", value: request.hint)
                    }
                }
                .padding(OneDayMetrics.spacingSM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.settingsGroupCorner))

                Text(kind.explanation)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.pageHint)
                    .fixedSize(horizontal: false, vertical: true)

                if kind == .saveLogin {
                    TextField("账号、邮箱或手机号", text: $identifier)
                        .textContentType(.username)
                        .keyboardType(.default)
                        .focused($focus, equals: .identifier)
                        .submitLabel(.next)
                        .onSubmit { focus = .secret }
                        .vaultPromptInput()
                        .accessibilityIdentifier("vault.prompt.identifier")
                }

                SecureField(kind.fieldTitle, text: $secret)
                    .textContentType(kind == .code ? .oneTimeCode : .password)
                    .keyboardType(kind == .code ? .asciiCapable : .default)
                    .focused($focus, equals: .secret)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .vaultPromptInput()
                    .accessibilityIdentifier(kind == .code ? "vault.prompt.code" : "vault.prompt.password")

                Button {
                    submit(kind)
                } label: {
                    Text(kind.action)
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: OneDayMetrics.settingsRowHeight)
                        .foregroundStyle(DesignTokens.onAccent)
                        .background(DesignTokens.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit(kind))
                .opacity(canSubmit(kind) ? 1 : 0.5)
                .accessibilityIdentifier("vault.prompt.confirm")
            }
            .padding(OneDayMetrics.spacingM)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private func destination(_ title: LocalizedStringKey, value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                Text(title).font(.caption).foregroundStyle(DesignTokens.secondaryText)
                Text(verbatim: value)
                    .font(.body.monospaced())
                    .foregroundStyle(DesignTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private func submit(_ target: Kind) {
        guard target == kind, canSubmit(target) else { return }
        switch target {
        case .saveLogin:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(["identifier": trimmedIdentifier, "password": secret]) else {
                clearInput()
                encodingFailed = true
                return
            }
            finish(String(decoding: data, as: UTF8.self))
        case .unlock:
            finish(secret)
        case .code:
            finish(code)
        }
    }

    private func finish(_ value: String) {
        guard !answered, scenePhase == .active else { return }
        answered = true
        clearInput()
        onAnswer(value)
    }

    private func clearInput() {
        focus = nil
        identifier = ""
        secret = ""
    }
}

private extension View {
    func vaultPromptInput() -> some View {
        self
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .writingToolsBehavior(.disabled)
            .privacySensitive()
            .font(.body)
            .foregroundStyle(DesignTokens.primaryText)
            .padding(.horizontal, OneDayMetrics.spacingM)
            .frame(minHeight: OneDayMetrics.settingsNavigationRowHeight)
            .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.settingsGroupCorner))
    }
}

/// A compact, dismissible confirmation in the same measured slot as the original request.
struct HermesVaultReceiptCard: View {
    let receipt: HermesVaultPrompts.Receipt
    let dismiss: () -> Void

    private var title: String {
        switch receipt.kind {
        case .login: L10n.string("登录信息已提交")
        case .unlock: L10n.string("解锁请求已提交")
        case .code: L10n.string("验证码已提交")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title3)
                .foregroundStyle(DesignTokens.success)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("chat.vault.submitted")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("关闭提示"))
            .accessibilityIdentifier("chat.vault.dismissReceipt")
        }
        .padding(.leading, 12)
        .padding(.vertical, 4)
        .background(DesignTokens.successSurface, in: RoundedRectangle(cornerRadius: 12))
        .onAppear {
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: title)
            }
        }
    }
}
