import SwiftUI
import WebKit

/// Tracks whether you're signed in to Instagram inside the app.
/// The sign-in happens on Instagram's own web page; the app only checks for Instagram's session cookie.
@MainActor
final class InstagramSession: ObservableObject {
    @Published private(set) var isSignedIn = false

    private var cookieStore: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    func refresh() async {
        isSignedIn = await instagramCookies().contains { $0.name == "sessionid" && !$0.value.isEmpty }
    }

    func instagramCookies() async -> [HTTPCookie] {
        await cookieStore.allCookies().filter { $0.domain.contains("instagram.com") }
    }

    func signOut() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                               for: records.filter { $0.displayName.contains("instagram") })
        await refresh()
    }
}

/// A web view that shares one persistent cookie store, so the Instagram sign-in sticks.
struct InstagramWebView: UIViewRepresentable {
    let url: URL
    /// Sign-in only: let Instagram's "approve in the Instagram app" links open the Instagram app.
    var allowsAppLinks = false
    var controller: WebViewController? = nil
    var onNavigate: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(allowsAppLinks: allowsAppLinks, logSteps: controller != nil, onNavigate: onNavigate)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        // Present as mobile Safari, so Instagram serves its standard login form that iOS password AutoFill recognizes.
        webView.customUserAgent = ReelMetadataFetcher.safariUA
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        controller?.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let allowsAppLinks: Bool
        let logSteps: Bool
        let onNavigate: ((URL) -> Void)?
        init(allowsAppLinks: Bool, logSteps: Bool, onNavigate: ((URL) -> Void)?) {
            self.allowsAppLinks = allowsAppLinks
            self.logSteps = logSteps
            self.onNavigate = onNavigate
        }

        @MainActor
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
            if scheme == "https" || scheme == "http" || scheme == "about" || scheme == "blob" || scheme == "data" {
                if let host = url.host, host.contains("apps.apple.com") || host.contains("itunes.apple.com") {
                    return .cancel
                }
                return .allow
            }
            // Instagram's login can ask you to approve it in the Instagram app: let that link open the app.
            if allowsAppLinks, ["instagram", "instagram-stories", "fb", "fb-messenger"].contains(scheme) {
                if logSteps { Diagnostics.log("sign-in · opening \(scheme) app") }
                await UIApplication.shared.open(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url else { return }
            if logSteps { Diagnostics.log("sign-in · page \(url.path) · title=\(webView.title ?? "-")") }
            onNavigate?(url)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if logSteps { Diagnostics.log("sign-in · load failed \((error as NSError).code) \(error.localizedDescription)") }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let code = (error as NSError).code
            // -999 is a cancelled load (e.g. an app link we opened); not worth logging.
            if logSteps, code != NSURLErrorCancelled { Diagnostics.log("sign-in · load failed \(code) \(error.localizedDescription)") }
        }

        /// iOS can unload a web page while you're in another app (approving the login, reading a code).
        /// Reload where it was instead of leaving a blank screen.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if logSteps { Diagnostics.log("sign-in · page was unloaded by iOS, reloading") }
            webView.reload()
        }
    }
}

/// Lets SwiftUI reload the sign-in page and know which step it's on.
@MainActor
final class WebViewController: ObservableObject {
    weak var webView: WKWebView?
    @Published var path = ""

    func reload() {
        guard let webView else { return }
        if webView.url == nil {
            webView.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        } else {
            webView.reload()
        }
    }
}

/// Instagram's own login page, inside the app. Closes itself once you're signed in.
///
/// Fastest path: with your Instagram password saved in Passwords (iCloud Keychain), tap the username
/// field and pick it above the keyboard — Face ID fills both fields. The password goes only to Instagram.
/// If Instagram asks to approve the login in the Instagram app, approve it there and come back:
/// the page continues by itself (or tap Reload).
struct InstagramSignInView: View {
    @EnvironmentObject private var session: InstagramSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var watcher = SignInWatcher()
    @StateObject private var web = WebViewController()

    /// Instagram's extra steps after the password: approve on another device, or enter a code.
    private var onVerificationStep: Bool {
        ["challenge", "two_factor", "auth_platform", "codeentry", "checkpoint"].contains { web.path.contains($0) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Group {
                    if onVerificationStep {
                        Label {
                            Text("Approving in the Instagram app? Approve it there, then come back here: this page continues on its own. If it doesn't, tap **Reload**.")
                        } icon: {
                            Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                        }
                    } else {
                        Label {
                            Text("Tap **Username**, then pick your saved login above the keyboard to fill it with Face ID.")
                        } icon: {
                            Image(systemName: "key.fill").foregroundStyle(.yellow)
                        }
                    }
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))

                InstagramWebView(url: URL(string: "https://www.instagram.com/accounts/login/")!,
                                 allowsAppLinks: true, controller: web) { url in
                    web.path = url.path
                    Task { await checkSignedIn() }
                }
                .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle("Sign in to Instagram")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Reload")
                }
            }
        }
        .onAppear {
            Diagnostics.log("sign-in · opened")
            // Instagram often logs in without loading a new page, so also watch for its session cookie.
            watcher.onChange = { Task { await checkSignedIn() } }
            watcher.start()
        }
        .onDisappear {
            watcher.stop()
            Diagnostics.log("sign-in · closed · signedIn=\(session.isSignedIn)")
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from approving in the Instagram app (or reading a code): check right away.
            if phase == .active {
                Diagnostics.log("sign-in · back in app · step=\(web.path)")
                Task { await checkSignedIn() }
            }
        }
        .task {
            // Belt and braces: check every 2 seconds while this screen is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await checkSignedIn()
            }
        }
    }

    private func checkSignedIn() async {
        await session.refresh()
        if session.isSignedIn {
            Diagnostics.log("sign-in · success")
            dismiss()
        }
    }
}

/// Calls `onChange` whenever the web views' cookies change (e.g. Instagram sets its session cookie).
@MainActor
final class SignInWatcher: NSObject, ObservableObject, WKHTTPCookieStoreObserver {
    var onChange: () -> Void = {}
    private var store: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    func start() { store.add(self) }
    func stop() { store.remove(self) }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in
            // Names only (never values), to see how far the login got.
            let names = await cookieStore.allCookies().filter { $0.domain.contains("instagram.com") }.map(\.name).sorted()
            Diagnostics.log("sign-in · cookies: \(names.joined(separator: ","))")
            self.onChange()
        }
    }
}
