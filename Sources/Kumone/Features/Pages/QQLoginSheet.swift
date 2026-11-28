import SwiftUI
import WebKit

struct QQLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QQLoginEmbeddedView(onSuccess: { dismiss() })
                .navigationTitle("QQ 音乐登录")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 620)
        #endif
    }
}

struct QQLoginEmbeddedView: View {
    var onSuccess: () -> Void

    private enum Mode: String, CaseIterable, Identifiable {
        case web = "网页登录"
        case cookie = "Cookie 导入"

        var id: String { rawValue }
    }

    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var mode: Mode = .web
    @State private var isWebLoading = true
    @State private var isSyncing = false
    @State private var webError: String?

    @State private var cookieInput = ""
    @State private var isImportingCookie = false
    @State private var cookieError: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .disabled(isSyncing || isImportingCookie)

            switch mode {
            case .web:
                webLoginPanel
            case .cookie:
                cookieImportPanel
            }
        }
    }

    // MARK: - Web Login

    private var webLoginPanel: some View {
        VStack(spacing: 0) {
            Text("在下方网页右上角点「登录」，完成后手动点击下方「同步登录状态」")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

            ZStack {
                QQWebView(isLoading: $isWebLoading)
                if isWebLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("正在加载 QQ 音乐…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 8) {
                if let webError {
                    Text(webError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    syncWebCookies()
                } label: {
                    HStack(spacing: 6) {
                        if isSyncing {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在读取登录状态…")
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("同步登录状态")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.large)
                .disabled(isSyncing)
            }
            .padding(16)
            .background(.bar)
        }
    }

    private func syncWebCookies() {
        isSyncing = true
        webError = nil
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { allCookies in
            Task { @MainActor in
                defer { isSyncing = false }
                do {
                    try await qqAuth.syncFromWebCookies(allCookies)
                    ToastCenter.shared.show("✓ QQ 音乐登录成功")
                    onSuccess()
                } catch {
                    webError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Cookie Import

    private var cookieImportPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("电脑浏览器打开 https://y.qq.com 登录 QQ 后，按 F12 → Network → 刷新页面，点任意请求，复制 Request Headers 里的整段 Cookie 粘贴到下方")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $cookieInput)
                    .font(.system(size: 12.5, design: .monospaced))
                    .frame(minHeight: 160)
                    .padding(8)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if cookieInput.isEmpty {
                            Text("uin=…; qm_keyst=…")
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                    }

                if let cookieError {
                    Text(cookieError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button {
                    importCookie()
                } label: {
                    HStack(spacing: 6) {
                        if isImportingCookie {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isImportingCookie ? "验证中…" : "验证并登录")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.large)
                .disabled(isImportingCookie || cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
    }

    private func importCookie() {
        let raw = cookieInput
        isImportingCookie = true
        cookieError = nil
        Task {
            defer { isImportingCookie = false }
            do {
                try await qqAuth.importCookieHeader(raw)
                ToastCenter.shared.show("✓ QQ 音乐登录成功")
                onSuccess()
            } catch {
                cookieError = error.localizedDescription
            }
        }
    }
}

// MARK: - Embedded WebView

#if os(iOS)
private struct QQWebView: UIViewRepresentable {
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = QQMusicAuth.webLoginUserAgent
        webView.load(URLRequest(url: QQMusicAuth.webLoginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: QQWebView
        init(parent: QQWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }
    }
}
#elseif os(macOS)
private struct QQWebView: NSViewRepresentable {
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = QQMusicAuth.webLoginUserAgent
        webView.load(URLRequest(url: QQMusicAuth.webLoginURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: QQWebView
        init(parent: QQWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }
    }
}
#endif
