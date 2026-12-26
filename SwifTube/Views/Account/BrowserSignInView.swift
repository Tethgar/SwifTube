import AppKit
import Observation
import SwiftUI
import WebKit

/// Helpers for the in-app browser sign-in window. The WebKit data store is
/// persistent, and the validated session is also saved with the account.
enum BrowserLoginSupport {
    /// Google's sign-in pages reject some embedded user agents; report the
    /// same desktop Safari agent as the previous Stream Tube browser flow.
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    static var signInURL: URL {
        URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=false&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop%26hl%3Den&hl=en")
            ?? URL(string: "https://www.youtube.com")!
    }

    /// Cookies from the login web view's persistent store, preferring
    /// youtube.com over google.com values for the same cookie name.
    @MainActor
    static func youtubeCookies() async -> [String: String] {
        struct Candidate {
            let name: String
            let value: String
            let priority: Int
            let domainLength: Int
            let pathLength: Int
        }
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let candidates = all.compactMap { cookie -> Candidate? in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let priority: Int
            if domain == "youtube.com" || domain.hasSuffix(".youtube.com") {
                priority = 3
            } else if domain == "google.com" || domain.hasSuffix(".google.com") {
                priority = 2
            } else {
                return nil
            }
            return Candidate(name: cookie.name, value: cookie.value, priority: priority,
                             domainLength: domain.count, pathLength: cookie.path.count)
        }
        let sorted = candidates.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.domainLength != b.domainLength { return a.domainLength > b.domainLength }
            if a.pathLength != b.pathLength { return a.pathLength > b.pathLength }
            return a.name < b.name
        }
        var out: [String: String] = [:]
        for candidate in sorted where out[candidate.name] == nil {
            out[candidate.name] = candidate.value
        }
        return out
    }

    @MainActor
    static func clearWebsiteData() async {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                    modifiedSince: .distantPast) {
                continuation.resume()
            }
        }
    }
}

@Observable
final class BrowserLoginWebModel {
    weak var webView: WKWebView?
    var isCancelled = false

    @MainActor func goBack() { webView?.goBack() }
    @MainActor func goForward() { webView?.goForward() }
    @MainActor func reload() { webView?.reload() }
}

struct BrowserLoginWebView: NSViewRepresentable {
    let url: URL
    let model: BrowserLoginWebModel
    let onNavigationFinished: (URL?) -> Void
    let onNavigationFailed: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = BrowserLoginSupport.desktopUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        model.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        model.webView = nsView
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
        if coordinator.parent.model.webView === nsView {
            coordinator.parent.model.webView = nil
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: BrowserLoginWebView

        init(_ parent: BrowserLoginWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "https" || scheme == "http" || scheme == "about" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onNavigationFinished(webView.url)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled {
                parent.onNavigationFailed(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled {
                parent.onNavigationFailed(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}

/// Embedded browser pane for signing in to Google/YouTube. As soon as the
/// window lands on a signed-in youtube.com page the cookies are harvested,
/// verified with YouTube, and saved with the account.
struct BrowserLoginPanel: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let onBack: () -> Void

    @State private var model = BrowserLoginWebModel()
    @State private var statusText = "Sign in with your Google account to connect YouTube."
    @State private var errorMessage: String?
    @State private var checking = false
    @State private var checkInFlight = false
    @State private var didConnect = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                toolbarButton("chevron.left", help: "Back in browser") { model.goBack() }
                toolbarButton("chevron.right", help: "Forward in browser") { model.goForward() }
                toolbarButton("arrow.clockwise", help: "Reload page") { model.reload() }
                Rectangle().fill(theme.hairline).frame(width: 1, height: 18).padding(.horizontal, 4)
                Text(statusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if checking { ProgressView().controlSize(.mini).tint(theme.accent) }
                Button("Sign-in options") {
                    model.isCancelled = true
                    onBack()
                }
                .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 9, verticalPadding: 5))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                    .disabled(checking)
                    .opacity(checking ? 0.45 : 1)
                Button {
                    Task { await checkCookies(auto: false) }
                } label: {
                    Text(checking ? "Connecting…" : "Connect")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.accent))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(checking)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.elevated)

            DividerLine()

            if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.danger)
                    Text(errorMessage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        self.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(theme.danger.opacity(0.1))
            }

            ZStack {
                BrowserLoginWebView(
                    url: BrowserLoginSupport.signInURL,
                    model: model,
                    onNavigationFinished: { url in
                        guard let host = url?.host?.lowercased(),
                              host == "youtube.com" || host.hasSuffix(".youtube.com") else { return }
                        Task { await checkCookies(auto: true) }
                    },
                    onNavigationFailed: { message in
                        if !didConnect { errorMessage = "Page failed to load: \(message)" }
                    }
                )
                if checking {
                    Color.black.opacity(0.1)
                    ProgressView("Connecting your YouTube session…")
                        .padding(18)
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                        .shadow(color: theme.shadow, radius: 16, y: 6)
                }
            }
        }
        .frame(width: 860, height: 560)
        .onDisappear { model.isCancelled = true }
    }

    private func toolbarButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
                .frame(width: 26, height: 24)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @MainActor
    private func checkCookies(auto: Bool) async {
        guard !checkInFlight, !didConnect, !model.isCancelled, app.account.isSignInPresented else { return }
        checkInFlight = true
        defer { checkInFlight = false }
        let cookies = await BrowserLoginSupport.youtubeCookies()
        guard !model.isCancelled, app.account.isSignInPresented else { return }
        guard AccountParsing.hasBrowserLogin(cookies) else {
            if !auto {
                errorMessage = "Sign-in isn't complete yet. Finish signing in to YouTube in the window, then choose Connect again."
            }
            return
        }
        checking = true
        defer { if !didConnect { checking = false } }
        do {
            _ = try await app.account.completeBrowserSignIn(cookies: cookies)
            didConnect = true
            statusText = "Connected"
            errorMessage = nil
        } catch {
            statusText = "Couldn't verify the YouTube session."
            errorMessage = "Couldn't connect the browser session: \(error.localizedDescription)"
        }
    }
}
