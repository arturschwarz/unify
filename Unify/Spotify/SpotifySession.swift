import Foundation

struct StoredCredential {
    let username: String
    let bytes: Data
}

/// The Spotify account: a ClientToken for this installation, then Login5 for the user
/// (protocol/02-client-token.md and 03-login5.md in the Android app). Only the stored credential is kept
/// (in the keychain); access tokens are renewed from it when a request needs one.
actor SpotifySession {
    static let shared = SpotifySession()

    struct Headers: Equatable {
        let client: String
        let user: String
    }

    private struct ClientGrant {
        let token: String
        let validUntil: Date
        let domains: Set<String>

        func token(for host: String) throws -> String {
            if !domains.isEmpty, !domains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                throw SpotifyFailure(message: "The client token does not cover the \(host) service.")
            }
            return token
        }
    }

    private struct UserGrant {
        let access: String
        let validUntil: Date
        let credential: StoredCredential?
    }

    let deviceID: String
    private var clientGrant: ClientGrant?
    private var userGrant: UserGrant?
    private var stored: StoredCredential?

    private static let vaultAccount = "spotify.login5"

    init() {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "spotify.deviceID") {
            deviceID = id
        } else {
            // A random UUID generated once per installation, as the Android app does.
            let id = UUID().uuidString.lowercased()
            defaults.set(id, forKey: "spotify.deviceID")
            deviceID = id
        }
        if let saved = Keychain.loadJSON(account: Self.vaultAccount),
           let username = saved.string("username"),
           let encoded = saved.string("credential"),
           let bytes = Data(base64Encoded: encoded) {
            stored = StoredCredential(username: username, bytes: bytes)
        }
    }

    var username: String? { stored?.username ?? userGrant?.credential?.username }

    func requireUsername() throws -> String {
        guard let name = username else { throw SpotifyFailure.auth("Sign in to your Spotify account first.") }
        return name
    }

    // MARK: Sign-in

    /// Login5 v4 with an email address (field 111): Spotify mails a code, asked for through [code].
    func signIn(email: String, code: @escaping @Sendable (Int) async throws -> String) async throws {
        let client = try await clientToken().token(for: "login5.spotify.com")
        let credential = proto { $0.string(1, email) }
        let grant = try await exchange(clientToken: client, method: 111, credential: credential, version: 4,
                                       flowID: UUID().uuidString.lowercased(), requestCode: code)
        save(grant, previous: nil)
    }

    /// Password sign-in: `NativePassword` as field 101 of a v4 request, v3 only if v4 is refused as a protocol.
    func signIn(username: String, password: String, code: @escaping @Sendable (Int) async throws -> String) async throws {
        let client = try await clientToken().token(for: "login5.spotify.com")
        let credential = proto {
            $0.string(1, username)
            $0.string(2, password)
        }
        let grant: UserGrant
        do {
            grant = try await exchange(clientToken: client, method: 101, credential: credential, version: 4,
                                       flowID: UUID().uuidString.lowercased(), requestCode: code)
        } catch let failure as SpotifyFailure where failure.kind == .protocolRefused {
            grant = try await exchange(clientToken: client, method: 101, credential: credential, version: 3,
                                       flowID: nil, requestCode: code)
        }
        save(grant, previous: nil)
    }

    /// Sign-in with Google: `GoogleSignInCredential` as field 108 (protocol/03-login5.md). The ID token
    /// is tried first (v4 field 3), then the auth code with its redirect (fields 1 and 2); v3 for the
    /// code if v4 is refused as a protocol. The account must be linked to a Spotify account.
    func signInGoogle(authCode: String?, idToken: String?, redirectURI: String) async throws {
        let client = try await clientToken().token(for: "login5.spotify.com")
        var attempts: [(kind: String, credential: Data)] = []
        if let idToken, !idToken.isEmpty { attempts.append(("id_token", proto { $0.string(3, idToken) })) }
        if let authCode, !authCode.isEmpty { attempts.append(("auth_code", proto { $0.string(1, authCode); $0.string(2, redirectURI) })) }
        guard !attempts.isEmpty else { throw SpotifyFailure(message: "Google did not return a sign-in.") }
        func noCode(_ length: Int) async throws -> String { throw SpotifyFailure(message: "Spotify asked for a check Unify cannot show for a Google sign-in.") }
        var refused: Error?
        for attempt in attempts {
            do {
                let grant = try await exchange(clientToken: client, method: GOOGLE_SIGN_IN, credential: attempt.credential,
                                               version: 4, flowID: UUID().uuidString.lowercased(), requestCode: noCode)
                save(grant, previous: nil)
                return
            } catch let failure as SpotifyFailure where failure.kind == .protocolRefused {
                refused = failure
                if attempt.kind == "auth_code" {
                    let grant = try await exchange(clientToken: client, method: GOOGLE_SIGN_IN, credential: attempt.credential,
                                                   version: 3, flowID: nil, requestCode: noCode)
                    save(grant, previous: nil)
                    return
                }
            } catch {
                refused = error
            }
        }
        throw refused ?? SpotifyFailure(message: "Spotify did not accept this Google account. It must be linked to a Spotify account.")
    }

    func signOut() {
        stored = nil
        userGrant = nil
        Keychain.delete(account: Self.vaultAccount)
    }

    // MARK: Requests

    /// The two tokens a spclient request carries. A token the server just refused ([rejected]) is renewed.
    func headers(host: String, rejected: Headers? = nil) async throws -> Headers {
        if let rejected, userGrant?.access == rejected.user { userGrant = nil }
        let client = try await clientToken().token(for: host)
        if let grant = userGrant, grant.validUntil > Date() { return Headers(client: client, user: grant.access) }
        guard let credential = stored else { throw SpotifyFailure.auth() }
        let login = try await clientToken().token(for: "login5.spotify.com")
        let grant = try await exchange(clientToken: login, method: 100, credential: proto {
            $0.string(1, credential.username)
            $0.bytes(2, credential.bytes)
        }, version: 3, flowID: nil) { _ in throw SpotifyFailure.auth("Spotify requires signing in again.") }
        save(grant, previous: credential)
        return Headers(client: client, user: grant.access)
    }

    private func save(_ grant: UserGrant, previous: StoredCredential?) {
        if let credential = grant.credential {
            Keychain.saveJSON(["username": credential.username, "credential": credential.bytes.base64EncodedString()],
                              account: Self.vaultAccount)
        }
        stored = grant.credential ?? previous
        userGrant = grant
    }

    // MARK: ClientToken

    /// The domains the installation's client token covers; obtains one if needed. No account is involved.
    func clientTokenDomains() async throws -> Set<String> { try await clientToken().domains }

    private func clientToken() async throws -> ClientGrant {
        if let grant = clientGrant, grant.validUntil > Date() { return grant }
        let grant = try await acquireClientToken()
        clientGrant = grant
        return grant
    }

    private func acquireClientToken() async throws -> ClientGrant {
        let platform = SpotifyAndroid.deviceData()
        let deviceID = deviceID
        var request = proto { message in
            message.int(1, 1)
            message.message(2) { data in
                data.string(1, SpotifyAndroid.version)
                data.string(2, SpotifyAndroid.clientID)
                data.message(3) { sdk in
                    sdk.message(1) { $0.bytes(1, platform) }
                    sdk.string(2, deviceID)
                }
            }
        }
        for _ in 0..<3 {
            let response = try await post(URL(static: "https://clienttoken.spotify.com/v1/clienttoken"), request, "ClientToken")
            if let granted = response.message(2) {
                guard let token = granted.text(1), Self.isToken(token) else {
                    throw SpotifyFailure(message: "The server returned an invalid token.")
                }
                let expires = granted.number(2) ?? 0
                let refresh = granted.number(3).flatMap { $0 > 0 ? $0 : nil } ?? expires
                let domains = Set(granted.messages(4).compactMap { $0.text(1) }
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }.filter { !$0.isEmpty })
                return ClientGrant(token: token, validUntil: try Self.deadline(seconds: min(expires, refresh)), domains: domains)
            }
            guard let challenges = response.message(3) else { throw SpotifyFailure(message: "ClientToken: unknown response.") }
            guard let state = challenges.text(1), !state.isEmpty else {
                throw SpotifyFailure(message: "ClientToken: missing challenge state.")
            }
            var answers = [Data]()
            for challenge in challenges.messages(2) {
                guard challenge.number(1) == 3, let hashcash = challenge.message(4) else {
                    throw SpotifyFailure(message: "ClientToken: unsupported challenge \(challenge.number(1) ?? -1).")
                }
                guard let prefix = hashcash.text(2).flatMap(Data.init(hex:)) else {
                    throw SpotifyFailure(message: "Invalid Hashcash prefix.")
                }
                let suffix = try await Hashcash.solve(context: Data(), prefix: prefix, bits: hashcash.number(1) ?? 0)
                answers.append(proto { answer in
                    answer.int(1, 3)
                    answer.message(4) { $0.string(1, suffix.hex.uppercased()) }
                })
            }
            if answers.isEmpty { throw SpotifyFailure(message: "ClientToken: empty challenge.") }
            request = proto { message in
                message.int(1, 2)
                message.message(3) { reply in
                    reply.string(1, state)
                    for answer in answers { reply.bytes(2, answer) }
                }
            }
        }
        throw SpotifyFailure(message: "ClientToken: the server keeps renewing the challenge.")
    }

    // MARK: Login5

    private func exchange(clientToken: String, method: Int, credential: Data, version: Int, flowID: String?,
                          requestCode: @escaping @Sendable (Int) async throws -> String) async throws -> UserGrant {
        var context: Data?
        var solutions = [Data]()
        var codeSubmitted = false
        let deviceID = deviceID
        for _ in 0..<4 {
            let body = proto { message in
                message.message(1) { info in
                    info.string(1, SpotifyAndroid.clientID)
                    info.string(2, deviceID)
                }
                if let context { message.bytes(2, context) }
                if !solutions.isEmpty { message.message(3) { list in solutions.forEach { list.bytes(1, $0) } } }
                if version == 4, let flowID { message.string(6, flowID) }
                message.bytes(method, credential)
            }
            let response: Proto
            do {
                response = try await post(URL(string: "https://login5.spotify.com/v\(version)/login")!, body, "Spotify sign-in",
                                          headers: ["client-token": clientToken])
            } catch let failure as SpotifyFailure where failure.status == 400 {
                throw SpotifyFailure(message: "Spotify rejected login protocol v\(version).", status: 400, kind: .protocolRefused)
            }
            if let ok = response.message(1) { return try readGrant(ok) }
            if let error = response.number(2) {
                switch error {
                case 1:
                    let message = method == 111 && codeSubmitted ? "Spotify rejected the login code. Start signing in again."
                        : method == 111 ? "Spotify rejected the email sign-in." : "Spotify rejected the credentials."
                    throw SpotifyFailure(message: message, status: 401)
                case 3: throw SpotifyFailure(message: "Spotify rejected login protocol v\(version).", kind: .protocolRefused)
                case 5: throw SpotifyFailure(message: "Spotify does not know this account.", status: 401)
                case 6, 8: throw SpotifyFailure(message: "Spotify asks to try again later.", status: 429, kind: .rateLimited)
                default: throw SpotifyFailure(message: "Spotify sign-in rejected (code \(error)).")
                }
            }
            guard let challengeContext = response.bytes(5) else { throw SpotifyFailure(message: "Missing Login5 context.") }
            let challenges = response.message(3)?.messages(1) ?? []
            guard (1...4).contains(challenges.count) else { throw SpotifyFailure(message: "Unexpected Login5 challenge.") }
            context = challengeContext
            var next = [Data]()
            for challenge in challenges {
                if let hashcash = challenge.message(1) {
                    guard let prefix = hashcash.bytes(1) else { throw SpotifyFailure(message: "Invalid Hashcash challenge.") }
                    let started = DispatchTime.now().uptimeNanoseconds
                    let suffix = try await Hashcash.solve(context: challengeContext, prefix: prefix, bits: hashcash.number(2) ?? 0)
                    let elapsed = DispatchTime.now().uptimeNanoseconds - started
                    next.append(proto { solution in
                        solution.message(1) { cash in
                            cash.bytes(1, suffix)
                            cash.message(2) { duration in
                                duration.int(1, Int64(elapsed / 1_000_000_000))
                                duration.int(2, Int64(elapsed % 1_000_000_000))
                            }
                        }
                    })
                } else if let code = challenge.message(2) {
                    let length = code.number(2).flatMap { (1...12).contains($0) ? $0 : nil } ?? 6
                    let value = try await requestCode(length)
                    codeSubmitted = true
                    next.append(proto { solution in solution.message(2) { $0.string(1, value) } })
                } else {
                    throw SpotifyFailure(message: method == 101
                        ? "Spotify asks for a check Unify cannot show. Sign in with a code sent by email instead."
                        : "Spotify asks for a sign-in check that is not implemented.")
                }
            }
            solutions = next
        }
        throw SpotifyFailure(message: "Spotify keeps renewing the login challenge.")
    }

    private func readGrant(_ ok: Proto) throws -> UserGrant {
        guard let access = ok.text(2), Self.isToken(access) else { throw SpotifyFailure(message: "Invalid Login5 token.") }
        guard let expiry = ok.number(4), expiry > 0 else { throw SpotifyFailure(message: "Invalid Login5 token lifetime.") }
        var credential: StoredCredential?
        if let name = ok.text(1), !name.isEmpty, let bytes = ok.bytes(3), !bytes.isEmpty {
            credential = StoredCredential(username: name, bytes: bytes)
        }
        return UserGrant(access: access, validUntil: try Self.deadline(seconds: expiry), credential: credential)
    }

    // MARK: Helpers

    private func post(_ url: URL, _ body: Data, _ operation: String, headers: [String: String] = [:]) async throws -> Proto {
        var all = ["Accept": "application/x-protobuf", "Content-Type": "application/x-protobuf", "User-Agent": SpotifyAndroid.userAgent]
        all.merge(headers) { $1 }
        let data = try await SpotifyHTTP.send(HTTP.request(url, method: "POST", headers: all, body: body), operation)
        do { return try Proto(data) } catch { throw SpotifyFailure(message: "\(operation): unreadable answer.") }
    }

    /// Renewed a little early: 10 % of the lifetime, at most 30 s.
    private static func deadline(seconds: Int) throws -> Date {
        guard seconds > 0 else { throw SpotifyFailure(message: "Invalid token lifetime.") }
        return Date().addingTimeInterval(Double(seconds) - min(30, Double(seconds) / 10))
    }

    private static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x21...0x7e).contains($0.value) }
    }
}

/// Spotify's own transport rules: the Android user agent, `Retry-After` on 429 (once), statuses as [SpotifyFailure].
enum SpotifyHTTP {
    static func send(_ request: URLRequest, _ operation: String, expected: Set<Int> = []) async throws -> Data {
        var request = request
        request.setValue(SpotifyAndroid.userAgent, forHTTPHeaderField: "User-Agent")
        var limited = false
        while true {
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await HTTP.session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw SpotifyFailure(message: "\(operation): connection unavailable.")
            }
            guard let http = response as? HTTPURLResponse else { throw SpotifyFailure(message: "\(operation): no answer.") }
            if http.statusCode == 429 {
                let wait = min(max(Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5, 1), 15)
                if limited {
                    throw SpotifyFailure(message: "\(operation): Spotify is limiting requests. Try again in a minute.",
                                         status: 429, kind: .rateLimited)
                }
                limited = true
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw SpotifyFailure(message: "\(operation): HTTP response \(http.statusCode).", status: http.statusCode)
            }
            return data
        }
    }

    /// A spclient request with the bearer and client token; a 401 renews the access token and retries once.
    static func authenticated(_ path: String, query: [(String, String)] = [], operation: String, body: Data? = nil,
                              contentType: String = "application/x-protobuf",
                              session: SpotifySession = .shared) async throws -> Data {
        var url = URL(string: "https://spclient.wg.spotify.com/")!.appendingPathComponent(path)
        if !query.isEmpty { url = url.appendingQuery(query) }
        let host = url.host ?? "spclient.wg.spotify.com"
        func send(_ headers: SpotifySession.Headers) async throws -> Data {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(headers.user)", forHTTPHeaderField: "Authorization")
            request.setValue(headers.client, forHTTPHeaderField: "client-token")
            request.setValue(contentType, forHTTPHeaderField: "Accept")
            if let body {
                request.httpMethod = "POST"
                request.httpBody = body
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            } else {
                request.setValue("audio-track", forHTTPHeaderField: "x-accept-list-items")
            }
            return try await SpotifyHTTP.send(request, operation)
        }
        let headers = try await session.headers(host: host)
        do {
            return try await send(headers)
        } catch let failure as SpotifyFailure where failure.status == 401 {
            return try await send(try await session.headers(host: host, rejected: headers))
        }
    }
}
