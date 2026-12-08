import CryptoKit
import Foundation

/// The Google account signed in to YouTube Music, as its account menu shows it.
struct YouTubeAccountInfo: Equatable, Codable {
    var name: String
    var handle: String = ""
    var photoURL: URL?
}

/// What the web client sends for a signed-in user: its cookies and the identities read from the page.
struct YouTubeCredential: Equatable {
    var cookie: String
    var visitorData: String?
    var dataSyncID: String?

    var sapisid: String? { cookieValue(cookie, "SAPISID") ?? cookieValue(cookie, "__Secure-3PAPISID") }
}

/// The Google account used for YouTube Music library playlists. The cookies come from Google's own
/// sign-in page, opened in a web view, and are kept in the keychain. Catalogue and audio requests
/// never use them.
actor YouTubeAccount {
    static let shared = YouTubeAccount()
    private static let vaultAccount = "youtube.account"
    private static let origin = "https://music.youtube.com"

    private var credential: YouTubeCredential?
    private(set) var info: YouTubeAccountInfo?

    init() {
        if let saved = Keychain.loadJSON(account: Self.vaultAccount), let cookie = saved.string("cookie") {
            credential = YouTubeCredential(cookie: cookie, visitorData: saved.string("visitorData"), dataSyncID: saved.string("dataSyncId"))
            info = YouTubeAccountInfo(name: saved.string("name") ?? "YouTube Music", handle: saved.string("handle") ?? "",
                                      photoURL: saved.string("photo").flatMap(URL.init(string:)))
        }
    }

    var signedIn: Bool { credential != nil }

    /// Checks the cookies with the account menu, then keeps them. The identities read from the page can
    /// be refused (403) while the cookies alone open the account: those are tried without them.
    func connect(cookie: String, visitorData: String?, dataSyncID: String?) async throws -> YouTubeAccountInfo {
        let full = YouTubeCredential(cookie: cookie, visitorData: visitorData?.nilIfEmpty, dataSyncID: dataSyncID?.nilIfEmpty)
        var candidates = [full]
        for candidate in [YouTubeCredential(cookie: cookie, visitorData: full.visitorData), YouTubeCredential(cookie: cookie)]
        where !candidates.contains(candidate) { candidates.append(candidate) }
        var refused: Error?
        for candidate in candidates {
            for round in 0..<2 {
                do {
                    let response = try await request("account/account_menu", [:], credential: candidate)
                    guard let account = YouTubeParsing.accountMenu(response) else {
                        throw YouTubeFailure(message: "Google did not open a YouTube Music session.")
                    }
                    save(candidate, account)
                    return account
                } catch let failure as YouTubeFailure where failure.status == "403" {
                    refused = failure
                    // A session Google has just opened can be refused for a few seconds.
                    if round == 0 { try await Task.sleep(nanoseconds: 2_500_000_000) }
                }
            }
        }
        throw refused ?? YouTubeFailure(message: "Google did not open a YouTube Music session.")
    }

    func signOut() {
        credential = nil
        info = nil
        Keychain.delete(account: Self.vaultAccount)
    }

    private func save(_ value: YouTubeCredential, _ account: YouTubeAccountInfo?) {
        credential = value
        if let account { info = account }
        Keychain.saveJSON([
            "cookie": value.cookie, "visitorData": value.visitorData ?? "", "dataSyncId": value.dataSyncID ?? "",
            "name": info?.name ?? "", "handle": info?.handle ?? "", "photo": info?.photoURL?.absoluteString ?? "",
        ], account: Self.vaultAccount)
    }

    // MARK: Library

    /// Playlists of the library: the account's own, the ones it saved, and Liked Music.
    func libraryPlaylists() async throws -> [Music] {
        let first = try await request("browse", ["browseId": "FEmusic_liked_playlists"])
        var playlists = YouTubeParsing.libraryPlaylists(first)
        var seen = Set<String>()
        var token = YouTubeParsing.continuation(first, preferShelf: false)
        var pages = 0
        while let next = token, seen.insert(next).inserted, pages < 20 {
            pages += 1
            let page = try await request("browse", ["continuation": next])
            let rows = YouTubeParsing.libraryPlaylists(page)
            if rows.isEmpty { break }
            playlists += rows
            token = YouTubeParsing.continuation(page, preferShelf: false)
        }
        var ids = Set<String>()
        return playlists.filter { ids.insert($0.id).inserted }
    }

    /// A playlist as the account sees it, private ones included.
    func playlist(_ playlistID: String, limit: Int = 5000) async throws -> [Music] {
        let id = playlistID.replacingOccurrences(of: YouTubeIDs.playlist, with: "")
        let bare = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
        let first = try await request("browse", ["browseId": "VL\(bare)"])
        // The page can also hold a shelf of suggestions: only the playlist's own shelf is read.
        let shelf = firstInJSON(first) { $0.object("musicPlaylistShelfRenderer") }
        var rows = YouTubeParsing.trackRows(shelf ?? first)
        var seen = Set<String>()
        var token = YouTubeParsing.continuation(first, preferShelf: true)
        while let next = token, seen.insert(next).inserted, rows.count < limit {
            let page = try await request("browse", ["continuation": next])
            let more = YouTubeParsing.trackRows(page)
            if more.isEmpty { break }
            rows += more
            token = YouTubeParsing.continuation(page, preferShelf: false)
        }
        return Array(rows.prefix(limit))
    }

    // MARK: Requests

    private func request(_ endpoint: String, _ body: JSONObject, credential explicit: YouTubeCredential? = nil) async throws -> JSONObject {
        guard let credential = explicit ?? credential else { throw YouTubeFailure(message: "Connect a Google account first.", status: "401") }
        guard let sapisid = credential.sapisid else {
            throw YouTubeFailure(message: "The Google session is incomplete. Connect the account again.", status: "401")
        }
        var client: JSONObject = ["clientName": "WEB_REMIX", "clientVersion": YouTubeMusic.musicClientVersion,
                                  "hl": YouTubeMusic.language, "gl": YouTubeMusic.region]
        if let visitor = credential.visitorData { client["visitorData"] = visitor }
        var context: JSONObject = ["client": client]
        if let page = delegatedPageID(credential.dataSyncID) { context["user"] = ["onBehalfOfUser": page] }
        var payload = body
        payload["context"] = context
        var headers = [
            "Content-Type": "application/json", "Cookie": credential.cookie,
            "Authorization": sapisidHash(sapisid: sapisid, origin: Self.origin, now: Int(Date().timeIntervalSince1970)),
            "X-Goog-AuthUser": "0", "Origin": Self.origin, "X-Origin": Self.origin, "Referer": "\(Self.origin)/",
            "User-Agent": YouTubeMusic.browserAgent, "X-Goog-Api-Format-Version": "1",
            "X-YouTube-Client-Name": "67", "X-YouTube-Client-Version": YouTubeMusic.musicClientVersion,
        ]
        if let visitor = credential.visitorData { headers["X-Goog-Visitor-Id"] = visitor }
        let url = URL(string: "\(Self.origin)/youtubei/v1/\(endpoint)?prettyPrint=false")!
        let (data, response) = try await HTTP.session.data(for: HTTP.request(url, method: "POST", headers: headers, body: jsonData(payload)))
        guard let http = response as? HTTPURLResponse else { throw YouTubeFailure(message: "YouTube Music did not answer.") }
        // Google rotates some cookies on its answers: the stored ones follow.
        if explicit == nil, self.credential == credential {
            let fields = http.allHeaderFields.reduce(into: [String: String]()) { all, field in
                if let name = field.key as? String, let value = field.value as? String { all[name] = value }
            }
            let setCookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).map { cookie in
                cookie.expiresDate.map { $0 < Date() } == true ? "\(cookie.name)=; Max-Age=0" : "\(cookie.name)=\(cookie.value)"
            }
            if !setCookies.isEmpty {
                let merged = mergeCookies(credential.cookie, setCookies: setCookies)
                if merged != credential.cookie { save(YouTubeCredential(cookie: merged, visitorData: credential.visitorData, dataSyncID: credential.dataSyncID), nil) }
            }
        }
        if http.statusCode == 401 { throw YouTubeFailure(message: "Google closed the session. Connect the account again.", status: "401") }
        guard (200..<300).contains(http.statusCode) else {
            // A brand-account delegation that is refused: once more as the main account.
            if http.statusCode == 403, context["user"] != nil, explicit == nil {
                let main = YouTubeCredential(cookie: credential.cookie, visitorData: credential.visitorData)
                save(main, nil)
                return try await request(endpoint, body)
            }
            throw YouTubeFailure(message: "YouTube Music answered \(http.statusCode).", status: "\(http.statusCode)")
        }
        return try parseJSONObject(data)
    }
}

/// The `Authorization` value of the web client: SHA-1 of "seconds SAPISID origin", in hexadecimal.
func sapisidHash(sapisid: String, origin: String, now: Int) -> String {
    let digest = Insecure.SHA1.hash(data: Data("\(now) \(sapisid) \(origin)".utf8))
    return "SAPISIDHASH \(now)_" + digest.map { String(format: "%02x", $0) }.joined()
}

func cookieValue(_ cookie: String, _ name: String) -> String? {
    cookie.split(separator: ";").map { $0.trimmed }.first { $0.hasPrefix("\(name)=") }
        .map { String($0.dropFirst(name.count + 1)) }?.nilIfEmpty
}

/// `Set-Cookie` values applied to a `Cookie` header: new values replace old ones, expired cookies are removed.
func mergeCookies(_ cookie: String, setCookies: [String]) -> String {
    var names = [String]()
    var values = [String: String]()
    for part in cookie.split(separator: ";").map({ $0.trimmed }) where part.contains("=") {
        let name = String(part.prefix { $0 != "=" })
        if values[name] == nil { names.append(name) }
        values[name] = String(part.drop { $0 != "=" }.dropFirst())
    }
    for header in setCookies {
        let pair = header.split(separator: ";", maxSplits: 1).first.map { String($0).trimmed } ?? ""
        guard pair.contains("=") else { continue }
        let name = String(pair.prefix { $0 != "=" })
        let value = String(pair.drop { $0 != "=" }.dropFirst())
        let attributes = header.split(separator: ";").dropFirst().map { $0.trimmed.lowercased() }
        let expired = value.isEmpty || attributes.contains { $0 == "max-age=0" || $0.hasPrefix("max-age=-") } ||
            attributes.contains { $0.hasPrefix("expires=") && $0.contains("1970") }
        if expired {
            values[name] = nil
            names.removeAll { $0 == name }
        } else {
            if values[name] == nil { names.append(name) }
            values[name] = value
        }
    }
    return names.compactMap { name in values[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
}

/// The page id of a brand account: `DATASYNC_ID` reads "pageId||accountId" for a brand account and
/// "accountId||" for the main one, which needs no delegation.
func delegatedPageID(_ dataSyncID: String?) -> String? {
    guard let parts = dataSyncID?.components(separatedBy: "||"), parts.count >= 2,
          !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
    return parts[0]
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
