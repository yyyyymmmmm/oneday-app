import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI
import WebKit

struct CardFenceDocumentView: View {
    let document: CardFenceDocument
    let title: String?

    var body: some View {
        Group {
            switch document {
            case .connect(let connection):
                ConnectionCard(connection: connection)
            case .html, .htmlReference:
                HTMLCard(document: document, title: title)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

private struct ConnectionCard: View {
    let connection: CardFenceDocument.Connection
    @Environment(\.openURL) private var openURL
    @State private var checking = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "link")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    .frame(width: 40, height: 40)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: connection.service)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    Text(verbatim: connection.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(DesignTokens.secondaryText)
                        .environment(\.layoutDirection, .leftToRight)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(verbatim: connection.permissionSummary)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)
                .lineLimit(2)
            Button {
                Haptics.selection()
                checking = true
            } label: {
                Text("去授权")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(DesignTokens.accent, in: Capsule())
                    .frame(minHeight: OneDayMetrics.minTapTarget)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.connect.review")
        }
        .padding(12)
        .sheet(isPresented: $checking) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                        Text(verbatim: connection.service)
                            .font(.title3.weight(.semibold))
                        Text(verbatim: connection.permissionSummary)
                        Text(verbatim: "https://" + connection.host)
                            .font(.body.monospaced())
                            .environment(\.layoutDirection, .leftToRight)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 10))
                        Text("链接由助手提供。请核对域名和服务商，实际权限以网站为准。")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                        if failed {
                            Text("无法打开此链接，请核对网址后重试。")
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Button {
                            openURL(connection.url) { accepted in
                                if accepted { checking = false }
                                failed = !accepted
                            }
                        } label: {
                            Label("在浏览器中打开", systemImage: "safari")
                                .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DesignTokens.accent)
                        .accessibilityIdentifier("chat.connect.open")
                    }
                    .foregroundStyle(DesignTokens.primaryText)
                    .padding(OneDayMetrics.pageGutter)
                }
                .background(DesignTokens.pageBackground)
                .navigationTitle("确认授权网站")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) { checking = false }
                    }
                }
            }
            .fullscreenPopBridge()
            .presentationDetents([.medium, .large])
        }
    }
}

private struct HTMLCard: View {
    let document: CardFenceDocument
    let title: String?
    @State private var showing = false

    var body: some View {
        Button {
            Haptics.selection()
            showing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title3)
                    .foregroundStyle(DesignTokens.accent)
                    .frame(width: 40, height: 40)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title ?? L10n.string("HTML 卡片"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    Text("静态预览 · 可查看源码")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("加载")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(DesignTokens.accent, in: Capsule())
                    .layoutPriority(1)
            }
            .padding(12)
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.html.load")
        .sheet(isPresented: $showing) {
            HTMLDocumentPreview(document: document)
                .presentationDetents([.large])
        }
    }
}

private struct HTMLDocumentPreview: View {
    let document: CardFenceDocument
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var source: String?
    @State private var rules: WKContentRuleList?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView {
                        Label("暂时无法预览", systemImage: "doc.badge.ellipsis")
                    } description: {
                        Text(verbatim: error)
                    } actions: {
                        Button("重试") {
                            self.error = nil
                            attempt += 1
                        }
                    }
                } else if let source, let rules {
                    StaticCardWebView(html: source, rules: rules) {
                        error = L10n.string("预览已中断，请重新加载。")
                    }
                } else {
                    ProgressView("正在加载卡片…")
                }
            }
            .navigationTitle("HTML 静态预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let source {
                        NavigationLink {
                            ScrollView {
                                Text(verbatim: source)
                                    .font(DesignTokens.codeFootnote)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(OneDayMetrics.pageGutter)
                            }
                            .navigationTitle("卡片源码")
                            .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            Label("查看源码", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .fullscreenPopBridge()
        .tint(DesignTokens.accent)
        .task(id: attempt) { await load() }
        .onChange(of: appState.accountGeneration) { _, _ in dismiss() }
        .onChange(of: appState.config) { _, _ in dismiss() }
    }

    private func load() async {
        let owner = appState.accountGeneration
        let config = appState.config
        do {
            let html: String
            switch document {
            case .html(let text):
                html = text
            case .htmlReference(let id):
                let part = try await appState.performAdmin { client, active in
                    try await client.fileCatalogTicket(config: active, fileID: id)
                }
                guard let config, appState.config == config, owner == appState.accountGeneration,
                      let url = CardFenceDocument.downloadURL(for: part, id: id, config: config),
                      let size = part.fileSize else { throw PreviewFailure.invalidFile }
                try Task.checkCancellation()
                html = try await PreviewDownload.read(url: url, size: size, id: id)
            case .connect:
                throw PreviewFailure.invalidFile
            }
            try Task.checkCancellation()
            guard owner == appState.accountGeneration, config == appState.config else { return }
            // No document is given to WebKit until the blocking policy is installed.
            guard let store = WKContentRuleListStore.default() else { throw PreviewFailure.invalidFile }
            let blocker: WKContentRuleList? = try await store.compileContentRuleList(
                forIdentifier: "HodieStaticCardNoNetworkV1",
                encodedContentRuleList: #"[{"trigger":{"url-filter":"://"},"action":{"type":"block"}}]"#)
            try Task.checkCancellation()
            guard let blocker else { throw PreviewFailure.invalidFile }
            guard owner == appState.accountGeneration, config == appState.config else { return }
            rules = blocker
            source = html
        } catch {
            guard !Task.isCancelled, owner == appState.accountGeneration, config == appState.config else { return }
            self.error = error is PreviewFailure
                ? L10n.string("仅支持 1 MB 以内、内容校验通过的静态 HTML 文件。")
                : L10n.string("请检查连接，或让助手重新交付文件。")
        }
    }
}

private enum PreviewFailure: Error { case invalidFile }

/// A redirect must never cause a second request to a different destination.
private final class PreviewDownload: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    static func read(url: URL, size: Int64, id: String) async throws -> String {
        let (bytes, response) = try await OneDayNetworkTransport.shared.standardSession
            .bytes(for: URLRequest(url: url), delegate: PreviewDownload())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              response.expectedContentLength < 0 || response.expectedContentLength <= size
        else { throw PreviewFailure.invalidFile }
        var data = Data()
        data.reserveCapacity(Int(size))
        for try await byte in bytes {
            guard data.count < size else { throw PreviewFailure.invalidFile }
            data.append(byte)
        }
        guard let html = CardFenceDocument.verifiedHTML(data, id: id, declaredSize: size)
        else { throw PreviewFailure.invalidFile }
        return html
    }
}

private struct StaticCardWebView: UIViewRepresentable {
    let html: String
    let rules: WKContentRuleList
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isTextInteractionEnabled = false
        config.userContentController.add(rules)
        config.dataDetectorTypes = []
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        let page = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'none'; connect-src 'none'; img-src 'none'; frame-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>:root{color-scheme:light dark}body{font: -apple-system-body; margin:16px; overflow-wrap:anywhere}a{pointer-events:none!important}*{-webkit-touch-callout:none!important}</style>
        </head><body inert>\(html)</body></html>
        """
        web.loadHTMLString(page, baseURL: nil)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.navigationDelegate = nil
        web.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onFailure: () -> Void
        private var initial = true
        init(onFailure: @escaping () -> Void) { self.onFailure = onFailure }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard initial, action.targetFrame?.isMainFrame == true,
                  action.navigationType == .other,
                  action.request.url?.absoluteString == "about:blank"
            else { return .cancel }
            initial = false
            return .allow
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure() }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onFailure()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            onFailure()
        }
    }
}
