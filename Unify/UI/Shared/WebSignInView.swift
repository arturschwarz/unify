import Observation
import SwiftUI
import WebKit

/// A service's own sign-in, shown in a dedicated browser window inside Unify (its own window with an
/// address bar, back/forward and reload, on the WebKit engine). Unify never sees the password: for
/// Google and SoundCloud it reads the session the page leaves in its own window's cookies; for
/// Spotify it captures the code and ID token Google returns and sends them to Login5. Nothing is
/// read from the user's other browsers.
enum WebSignIn: String, Identifiable, Hashable, Codable {
    case spotifyGoogle, google, soundCloud
    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotifyGoogle: "Sign in to Spotify"
        case .google: "Sign in to YouTube Music"
        case .soundCloud: "Sign in to SoundCloud"
        }
    }

    var start: URL {
        switch self {
        case .spotifyGoogle:
            SpotifyGoogle.authorizationURL(state: UUID().uuidString, nonce: UUID().uuidString)
        case .google:
            URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true" +
                "&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F")!
        case .soundCloud:
            URL(string: "https://soundcloud.com/signin")!
        }
    }
}

enum WebSession {
    case spotifyGoogle(code: String?, idToken: String?)
    case google(cookie: String, visitorData: String?, dataSyncID: String?)
    case soundCloud(token: String, refreshToken: String?)
}

/// The browser's navigation state, shared between the chrome and the web view.
@MainActor
@Observable
final class BrowserState {
    var addressText = ""
    var currentURL: URL?
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    @ObservationIgnored weak var webView: WKWebView?

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reloadOrStop() { if isLoading { webView?.stopLoading() } else { webView?.reload() } }

    /// Navigates to what was typed in the address bar, adding https:// and treating plain words as a search.
    func submitAddress() {
        let text = addressText.trimmed
        guard !text.isEmpty else { return }
        let url: URL?
        if text.contains(" ") || !text.contains(".") {
            url = URL(string: "https://www.google.com/search?q=" + (text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))
        } else {
            url = URL(string: text.contains("://") ? text : "https://\(text)")
        }
        if let url { webView?.load(URLRequest(url: url)) }
    }
}

/// The content of a login browser window: the chrome, the web view, and the handoff to the account.
struct BrowserWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kind: WebSignIn
    @State private var state = BrowserState()
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if let error {
                Text(error)
                    .font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.red.opacity(0.08))
            }
            Divider()
            SignInWebView(kind: kind, state: state, onSession: handle)
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 600)
        #endif
        .navigationTitle(kind.title)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(action: state.goBack) { Image(systemName: "chevron.backward") }.disabled(!state.canGoBack)
            Button(action: state.goForward) { Image(systemName: "chevron.forward") }.disabled(!state.canGoForward)
            Button(action: state.reloadOrStop) { Image(systemName: state.isLoading ? "xmark" : "arrow.clockwise") }
            @Bindable var state = state
            HStack(spacing: 6) {
                Image(systemName: state.currentURL?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Address", text: $state.addressText, onCommit: state.submitAddress)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
            if connecting { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func handle(_ session: WebSession) {
        guard !connecting else { return }
        connecting = true
        error = nil
        Task {
            do {
                switch session {
                case .spotifyGoogle(let code, let idToken):
                    try await model.connectSpotifyGoogle(code: code, idToken: idToken)
                case .google(let cookie, let visitor, let dataSync):
                    try await model.connectYouTube(cookie: cookie, visitorData: visitor, dataSyncID: dataSync)
                case .soundCloud(let token, let refresh):
                    try await model.connectSoundCloud(token: token, refreshToken: refresh)
                }
                dismiss()
            } catch {
                self.error = "The account could not be opened: \(error.localizedDescription)"
                connecting = false
            }
        }
    }
}

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

struct SignInWebView: PlatformViewRepresentable {
    let kind: WebSignIn
    let state: BrowserState
    let onSession: (WebSession) -> Void

    /// Google turns embedded browsers away; the page is shown as Safari would show it.
    static let safariAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    func makeCoordinator() -> Coordinator { Coordinator(kind: kind, state: state, onSession: onSession) }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { makeView(context: context) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
    #else
    func makeUIView(context: Context) -> WKWebView { makeView(context: context) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
    #endif

    private func makeView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // A clean start: no other account's session is reused, and nothing is kept after the window closes.
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.customUserAgent = Self.safariAgent
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        state.webView = view
        context.coordinator.start(view)
        view.load(URLRequest(url: kind.start))
        return view
    }

    private static func dismantle(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let kind: WebSignIn
        let state: BrowserState
        let onSession: (WebSession) -> Void
        private weak var view: WKWebView?
        private var timer: Timer?
        private var sentToMusic = false
        private var finished = false
        private var tokenSeenAt: Date?

        private static let musicHost = "music.youtube.com"
        private static let youtubeHomes: Set<String> = ["www.youtube.com", "m.youtube.com", "youtube.com"]
        private static let configReady = "(function(){try{return !!ytcfg.get('VISITOR_DATA')}catch(e){return false}})()"
        private static let readConfig = "(function(){try{return JSON.stringify({v:ytcfg.get('VISITOR_DATA')||'',d:ytcfg.get('DATASYNC_ID')||''})}catch(e){return '{}'}})()"
        /// The YouTube page is only here to sign in: its own player stays silent and hidden.
        private static let hidePlayer = "(function(){try{document.querySelectorAll('video,audio').forEach(function(m){m.pause()});" +
            "if(!document.getElementById('unify-hide')){var s=document.createElement('style');s.id='unify-hide';" +
            "s.textContent='ytmusic-player-bar,ytmusic-player-page,#player-bar-background{display:none!important}';document.head.appendChild(s)}}catch(e){}})()"

        init(kind: WebSignIn, state: BrowserState, onSession: @escaping (WebSession) -> Void) {
            self.kind = kind
            self.state = state
            self.onSession = onSession
        }

        func start(_ view: WKWebView) {
            self.view = view
            // The sites are single-page apps: the session can land without a page load, so it is looked for on a timer.
            timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        // MARK: Navigation chrome

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { sync(webView) }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { sync(webView) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            sync(webView)
            check()
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { sync(webView) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { sync(webView) }

        private func sync(_ webView: WKWebView) {
            state.isLoading = webView.isLoading
            state.canGoBack = webView.canGoBack
            state.canGoForward = webView.canGoForward
            state.currentURL = webView.url
            if let url = webView.url, !webView.url!.absoluteString.isEmpty { state.addressText = url.absoluteString }
        }

        // MARK: Spotify Google redirect

        /// Google's redirect back to Spotify carries the code and ID token in its fragment. It is caught
        /// before it loads, as the official app does: the browser never sends them anywhere.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard kind == .spotifyGoogle, !finished, let url = navigationAction.request.url,
                  let redirect = SpotifyGoogle.redirect(url) else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if redirect.code != nil || redirect.idToken != nil {
                finished = true
                stop()
                onSession(.spotifyGoogle(code: redirect.code, idToken: redirect.idToken))
            }
        }

        // MARK: Google / SoundCloud cookies

        private func check() {
            guard !finished, kind != .spotifyGoogle, let view else { return }
            view.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                MainActor.assumeIsolated { self?.inspect(cookies, in: view) }
            }
        }

        private func inspect(_ cookies: [HTTPCookie], in view: WKWebView) {
            guard !finished else { return }
            switch kind {
            case .google: inspectGoogle(cookies, view)
            case .soundCloud: inspectSoundCloud(cookies)
            case .spotifyGoogle: break
            }
        }

        private func inspectGoogle(_ cookies: [HTTPCookie], _ view: WKWebView) {
            let host = view.url?.host ?? ""
            if host == Self.musicHost { view.evaluateJavaScript(Self.hidePlayer) }
            // The cookies music.youtube.com receives: those of youtube.com and of music.youtube.com itself.
            let sent = cookies.filter { cookie in
                let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                return Self.musicHost == domain || Self.musicHost.hasSuffix(".\(domain)")
            }
            guard sent.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else { return }
            if Self.youtubeHomes.contains(host) {
                // Google may end the sign-in on www.youtube.com: the session is there, music.youtube.com reads it.
                if !sentToMusic {
                    sentToMusic = true
                    view.load(URLRequest(url: URL(string: "https://music.youtube.com")!))
                }
                return
            }
            guard host == Self.musicHost else { return }
            let header = sent.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            view.evaluateJavaScript(Self.configReady) { [weak self] ready, _ in
                guard (ready as? Bool) == true else { return }
                view.evaluateJavaScript(Self.readConfig) { result, _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.finished else { return }
                        let config = (result as? String).flatMap { try? parseJSONObject(Data($0.utf8)) }
                        self.finished = true
                        self.stop()
                        self.onSession(.google(cookie: header, visitorData: config?.string("v"), dataSyncID: config?.string("d")))
                    }
                }
            }
        }

        private func inspectSoundCloud(_ cookies: [HTTPCookie]) {
            let soundCloud = cookies.filter { $0.domain.hasSuffix("soundcloud.com") }
            guard let token = soundCloud.first(where: { $0.name == "oauth_token" && !$0.value.isEmpty })?.value else { return }
            let refresh = soundCloud.first { $0.name == "oauth_refresh_token" && !$0.value.isEmpty }?.value
            // Both come from one answer: the refresh cookie is waited for a moment once the access token is there.
            let seen = tokenSeenAt ?? Date()
            tokenSeenAt = seen
            guard refresh != nil || Date().timeIntervalSince(seen) > 3 else { return }
            finished = true
            stop()
            onSession(.soundCloud(token: token, refreshToken: refresh))
        }
    }
}
