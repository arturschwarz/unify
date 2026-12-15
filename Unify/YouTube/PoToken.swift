// Follows the Android app's `potoken` package (GPL-3.0): BotGuard proof-of-origin tokens, minted in a web page.
import Foundation
import os
import WebKit

struct PoTokenFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The messages of YouTube's attestation service (the Android app's `JavaScriptUtil`).
enum PoTokenMessages {
    struct Challenge: Equatable {
        let interpreter: String
        let program: String
        let globalName: String
    }

    /// The `Create` answer: the challenge, either plain or scrambled (base64 of bytes less 97).
    static func challenge(_ data: Data) throws -> Challenge {
        let answer = try array(data)
        let fields: [Any]
        if answer.count > 1, let scrambled = answer[1] as? String, let bytes = bytes(base64: scrambled) {
            fields = try array(Data(bytes.map { $0 &+ 97 }))
        } else {
            fields = answer.first as? [Any] ?? []
        }
        guard fields.count > 5, let program = fields[4] as? String, let globalName = fields[5] as? String,
              let interpreter = (fields[1] as? [Any])?.lazy.compactMap({ $0 as? String }).first else {
            throw PoTokenFailure(message: "YouTube’s challenge could not be read.")
        }
        return Challenge(interpreter: interpreter, program: program, globalName: globalName)
    }

    /// The `GenerateIT` answer: the integrity token and how many seconds it lasts.
    static func integrity(_ data: Data) throws -> (token: [UInt8], lifetime: TimeInterval) {
        let answer = try array(data)
        guard answer.count > 1, let text = answer[0] as? String, let token = bytes(base64: text),
              let lifetime = (answer[1] as? NSNumber)?.doubleValue else {
            throw PoTokenFailure(message: "YouTube gave no integrity token.")
        }
        return (token, lifetime)
    }

    /// YouTube's base64: the URL alphabet, with `.` for padding.
    static func bytes(base64: String) -> [UInt8]? {
        let standard = base64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: ".", with: "=")
        let padded = standard + String(repeating: "=", count: (4 - standard.count % 4) % 4)
        return Data(base64Encoded: padded).map { [UInt8]($0) }
    }

    /// A minted token as requests carry it.
    static func token(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    private static func array(_ data: Data) throws -> [Any] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw PoTokenFailure(message: "YouTube’s attestation answer is not a list.")
        }
        return array
    }
}

/// One loaded BotGuard: a hidden web page that has run YouTube's challenge, holds an integrity token
/// and mints tokens from it until that expires. Unify sends the two attestation requests itself.
///
/// Anonymously the page is a blank one that can load nothing from the network. For the signed-in
/// account it is the real music.youtube.com with the account's cookies, in a Safari identity that
/// matches the engine: YouTube's media servers did not accept tokens from the blank page for the
/// account's web clients and cut each address off after about a minute of media. YouTube's Trusted
/// Types policy forbids evaluating BotGuard's interpreter in the page's own script world, so it runs
/// in an isolated world, which shares the page's document, address and cookies.
@MainActor
final class PoTokenPage {
    /// Sends one attestation request (`Create` or `GenerateIT`) with its body.
    typealias Service = (_ endpoint: String, _ body: [String]) async throws -> Data

    private nonisolated static let requestKey = "O43z0dpjhgX20SCx4KAo"
    private nonisolated static let attestationKey = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"
    private nonisolated static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.3"

    private nonisolated static let log = Logger(subsystem: appIdentifier, category: "playback")
    private nonisolated static let safariAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    /// Where the signed-in page's BotGuard runs.
    private static let world = WKContentWorld.world(name: "unify.potoken")

    private let webView: WKWebView
    private let contentWorld: WKContentWorld
    private(set) var expires = Date.distantPast

    private init(webView: WKWebView, contentWorld: WKContentWorld) {
        self.webView = webView
        self.contentWorld = contentWorld
    }

    var expired: Bool { Date() >= expires }

    nonisolated static let youtube: Service = service(userAgent: userAgent)

    /// The attestation service, asked with [userAgent]: the page's own.
    nonisolated static func service(userAgent: String) -> Service {
        { endpoint, body in
            let request = HTTP.request(URL(string: "https://www.youtube.com/api/jnn/v1/\(endpoint)")!, method: "POST", headers: [
                "User-Agent": userAgent, "Accept": "application/json", "Content-Type": "application/json+protobuf",
                "x-goog-api-key": attestationKey, "x-user-agent": "grpc-web-javascript/0.1",
            ], body: try JSONSerialization.data(withJSONObject: body))
            return try await HTTP.data(request, "YouTube attestation").0
        }
    }

    /// A page for [cookie]'s account (the real music.youtube.com), or the blank anonymous page without one.
    static func load(cookie: String?) async throws -> PoTokenPage {
        if let cookie { return try await loadSignedIn(cookie: cookie) }
        return try await load()
    }

    static func load(service: Service = PoTokenPage.youtube) async throws -> PoTokenPage {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "unify.potoken", encodedContentRuleList: #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#)
        if let rules { configuration.userContentController.add(rules) }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = userAgent
        webView.loadHTMLString(PoTokenHTML.page, baseURL: URL(string: "https://www.youtube.com"))
        let page = PoTokenPage(webView: webView, contentWorld: .page)
        try await page.waitForScript()
        try await page.attest(service: service)
        return page
    }

    /// The real music.youtube.com, signed in with [cookie]. The cookies live in this page's memory only.
    static func loadSignedIn(cookie: String) async throws -> PoTokenPage {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // The page must not play anything.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let store = configuration.websiteDataStore.httpCookieStore
        let cookies = pageCookies(cookie)
        for cookie in cookies { await store.setCookie(cookie) }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        webView.customUserAgent = safariAgent
        webView.load(URLRequest(url: URL(string: "https://music.youtube.com/")!))
        let page = PoTokenPage(webView: webView, contentWorld: world)
        try await page.waitForSite()
        let helpers = PoTokenHTML.page.components(separatedBy: "<script>")[1].components(separatedBy: "</script>")[0]
        _ = try await page.call(helpers + """

            window.runBotGuard = runBotGuard;
            window.createPoTokenMinter = createPoTokenMinter;
            window.obtainPoToken = obtainPoToken;
            return true;
            """, [:])
        try await page.attest(service: service(userAgent: safariAgent))
        Self.log.notice("token page: signed-in YouTube Music ready, \(cookies.count, privacy: .public) cookies")
        return page
    }

    /// The cookies of a `Cookie` header for youtube.com, with the EU consent answered if it is not:
    /// otherwise the page would be the consent form.
    nonisolated static func pageCookies(_ header: String) -> [HTTPCookie] {
        var pairs = header.split(separator: ";").compactMap { part -> (String, String)? in
            let pieces = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count == 2, !pieces[0].isEmpty else { return nil }
            return (pieces[0], pieces[1])
        }
        if !pairs.contains(where: { $0.0 == "SOCS" || $0.0 == "CONSENT" }) { pairs.append(("SOCS", "CAI")) }
        return pairs.compactMap { name, value in
            HTTPCookie(properties: [.domain: ".youtube.com", .path: "/", .name: name, .value: value, .secure: "TRUE"])
        }
    }

    /// Runs YouTube's challenge and keeps the integrity token, which tokens are minted from.
    private func attest(service: Service) async throws {
        let challenge = try PoTokenMessages.challenge(try await service("Create", [Self.requestKey]))
        let response = try await call("""
            const result = await runBotGuard({
                interpreterJavascript: { privateDoNotAccessOrElseSafeScriptWrappedValue: interpreter },
                program: program, globalName: globalName });
            window.webPoSignalOutput = result.webPoSignalOutput;
            return result.botguardResponse;
            """, ["interpreter": challenge.interpreter, "program": challenge.program, "globalName": challenge.globalName])
        guard let botguard = response as? String else { throw PoTokenFailure(message: "BotGuard gave no answer.") }
        let integrity = try PoTokenMessages.integrity(try await service("GenerateIT", [Self.requestKey, botguard]))
        _ = try await call("await createPoTokenMinter(window.webPoSignalOutput, new Uint8Array(token)); return true;",
                           ["token": integrity.token.map(Int.init)])
        // Ten minutes of margin.
        expires = Date().addingTimeInterval(integrity.lifetime - 600)
    }

    /// A token bound to [identifier]: a video id or a visitor identity.
    func mint(_ identifier: String) async throws -> String {
        let result = try await call("return Array.from(await obtainPoToken(new Uint8Array(identifier)));",
                                    ["identifier": identifier.utf8.map(Int.init)])
        guard let numbers = result as? [NSNumber], !numbers.isEmpty else { throw PoTokenFailure(message: "No token was minted.") }
        return PoTokenMessages.token(numbers.map(\.uint8Value))
    }

    /// Waits for music.youtube.com itself to have loaded, not a consent or sign-in page.
    private func waitForSite() async throws {
        for _ in 0..<150 {
            let state = (try? await webView.evaluateJavaScript("document.readyState + ' ' + location.host")) as? String
            if state == "complete music.youtube.com" { return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let address = webView.url?.host ?? "nothing"
        throw PoTokenFailure(message: "YouTube Music did not load for the token page (it showed \(address)).")
    }

    private func waitForScript() async throws {
        for _ in 0..<200 {
            if (try? await webView.evaluateJavaScript("typeof runBotGuard")) as? String == "function" { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw PoTokenFailure(message: "The token page did not load.")
    }

    /// Runs [body] as an async function in the page, giving up after 20 seconds: a page whose process
    /// died would otherwise never answer.
    private func call(_ body: String, _ arguments: [String: Any]) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            var finished = false
            let finish: @MainActor (Result<Any?, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: contentWorld) { result in
                finish(result.map { $0 as Any? })
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                finish(.failure(PoTokenFailure(message: "The token page did not answer.")))
            }
        }
    }
}

/// Keeps one loaded page per visitor identity: the identity's token is minted once, each video's from
/// the same page (the Android app's `PoTokenGenerator`).
@MainActor
final class PoTokens {
    static let shared = PoTokens()

    struct Pair {
        /// Bound to the video: goes on the stream address.
        let video: String
        /// Bound to the visitor identity: goes in the web client's player request.
        let session: String
    }

    /// Loads a page: for the account whose cookie is given, or the anonymous one.
    private let load: (_ cookie: String?) async throws -> PoTokenPage
    private var current: (visitor: String, signedIn: Bool, loading: Task<(PoTokenPage, String), Error>)?

    init(load: @escaping (_ cookie: String?) async throws -> PoTokenPage = { try await PoTokenPage.load(cookie: $0) }) {
        self.load = load
    }

    /// Tokens for [videoID] and [visitor]; with the account's [cookie], minted on the signed-in page.
    /// Whatever stops them is a `PoTokenFailure`, so a reason can say that no token could be made.
    func pair(videoID: String, visitor: String, cookie: String? = nil) async throws -> Pair {
        do {
            return try await mintPair(videoID: videoID, visitor: visitor, cookie: cookie)
        } catch let failure as PoTokenFailure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A script error in the page: its own message, not WebKit's "A JavaScript exception occurred".
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            throw PoTokenFailure(message: message)
        }
    }

    private func mintPair(videoID: String, visitor: String, cookie: String?) async throws -> Pair {
        let (page, session, fresh) = try await ready(visitor, cookie: cookie)
        do {
            return Pair(video: try await page.mint(videoID), session: session)
        } catch where !fresh {
            // An old page may have died: one more try on a new one.
            current = nil
            let (page, session, _) = try await ready(visitor, cookie: cookie)
            return Pair(video: try await page.mint(videoID), session: session)
        }
    }

    private func ready(_ visitor: String, cookie: String?) async throws -> (PoTokenPage, String, fresh: Bool) {
        let signedIn = cookie != nil
        if let current, current.visitor == visitor, current.signedIn == signedIn,
           let (page, session) = try? await current.loading.value, !page.expired {
            return (page, session, false)
        }
        let load = self.load
        let loading = Task { () -> (PoTokenPage, String) in
            let page = try await load(cookie)
            return (page, try await page.mint(visitor))
        }
        current = (visitor, signedIn, loading)
        let (page, session) = try await loading.value
        return (page, session, true)
    }
}
