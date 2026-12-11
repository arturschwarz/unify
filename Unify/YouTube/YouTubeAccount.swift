import CryptoKit
import Foundation

/// The Google account signed in to YouTube Music, as its account menu shows it.
struct YouTubeAccountInfo: Equatable, Codable {
    var name: String
    var handle: String = ""
    var photoURL: URL?
}

/// A playlist songs can be saved to, as YouTube Music's "Save to playlist" dialog lists it.
struct YouTubePlaylistOption: Equatable {
    /// Without the `VL` of its page.
    let playlistID: String
    let title: String
    /// Whether it already holds every song asked about.
    let containsAll: Bool
}

/// What the web client sends for a signed-in user: its cookies and the identities read from the page.
struct YouTubeCredential: Equatable {
    var cookie: String
    var visitorData: String?
    var dataSyncID: String?

    var sapisid: String? { cookieValue(cookie, "SAPISID") ?? cookieValue(cookie, "__Secure-3PAPISID") }
}

/// The Google account signed in to YouTube Music, for its library playlists and, as in the Android app, for the
/// audio of tracks YouTube refuses to play anonymously. The cookies come from Google's own sign-in
/// page, opened in a web view, and are kept in the keychain. Catalogue and video requests never use them.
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

    /// Whether the session can be sent with a player request.
    var canPlay: Bool { credential?.sapisid != nil }
    var visitorData: String? { credential?.visitorData }
    /// The account's cookies, for the signed-in page that mints proof-of-origin tokens. Kept in memory only.
    var pageCookie: String? { credential?.cookie }

    /// A player answer for the signed-in listener, with the headers the Android app's InnerTubeX sends, and the
    /// cookie the stream address must be read with.
    /// [poToken] is the visitor-bound proof of origin a web client's request carries.
    func player(_ videoID: String, client: YouTubeClient, signatureTimestamp: Int?, visitorData: String?, poToken: String? = nil) async throws
        -> (answer: JSONObject, cookie: String) {
        guard let credential, let sapisid = credential.sapisid else {
            throw YouTubeFailure(message: "Connect a Google account first.", status: "401")
        }
        let origin = "https://\(client.host)"
        let cookie = playbackCookie(credential.cookie, language: YouTubeMusic.language, region: YouTubeMusic.region)
        var headers = [
            "Content-Type": "application/json", "User-Agent": client.userAgent, "Cookie": cookie,
            "Authorization": sapisidHash(sapisid: sapisid, origin: origin, now: Int(Date().timeIntervalSince1970)),
            "X-Goog-AuthUser": "0", "Origin": origin, "X-Origin": origin, "Referer": "\(origin)/",
            "X-Goog-Api-Format-Version": "1", "X-YouTube-Client-Name": client.number, "X-YouTube-Client-Version": client.version,
            "Accept-Language": "\(YouTubeMusic.language)-\(YouTubeMusic.region),\(YouTubeMusic.language);q=0.9",
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        let url = URL(string: "\(origin)/youtubei/v1/player?prettyPrint=false")!
        let body = client.playerBody(videoID: videoID, signatureTimestamp: signatureTimestamp, visitorData: visitorData, poToken: poToken)
        let (data, response) = try await HTTP.session.data(for: HTTP.request(url, method: "POST", headers: headers, body: body))
        guard let http = response as? HTTPURLResponse else { throw YouTubeFailure(message: "YouTube did not answer.") }
        keepRotatedCookies(http, url: url, sent: credential)
        guard (200..<300).contains(http.statusCode) else {
            throw YouTubeFailure(message: http.statusCode == 401 ? "Google closed the session. Connect the account again."
                : "YouTube answered \(http.statusCode).", status: "\(http.statusCode)")
        }
        return (try parseJSONObject(data), cookie)
    }

    /// Google rotates some cookies on its answers: the stored ones follow.
    private func keepRotatedCookies(_ http: HTTPURLResponse, url: URL, sent credential: YouTubeCredential) {
        guard self.credential == credential else { return }
        let fields = http.allHeaderFields.reduce(into: [String: String]()) { all, field in
            if let name = field.key as? String, let value = field.value as? String { all[name] = value }
        }
        let setCookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).map { cookie in
            cookie.expiresDate.map { $0 < Date() } == true ? "\(cookie.name)=; Max-Age=0" : "\(cookie.name)=\(cookie.value)"
        }
        guard !setCookies.isEmpty else { return }
        let merged = mergeCookies(credential.cookie, setCookies: setCookies)
        if merged != credential.cookie {
            save(YouTubeCredential(cookie: merged, visitorData: credential.visitorData, dataSyncID: credential.dataSyncID), nil)
        }
    }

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

    // MARK: Likes

    /// The videos of Liked Music: which songs show a filled heart.
    func likedVideoIDs() async throws -> Set<String> {
        Set(try await playlist("LM").map { $0.id }.filter { $0.hasPrefix(YouTubeIDs.track) }
            .map { String($0.dropFirst(YouTubeIDs.track.count)) })
    }

    /// Likes a video, which puts it in Liked Music, or takes the like back, as the web client's heart does.
    func setLiked(_ videoID: String, _ liked: Bool) async throws {
        _ = try await request(liked ? "like/like" : "like/removelike", ["target": ["videoId": videoID]])
    }

    // MARK: Adding to playlists

    /// The playlists [videoIDs] can be saved to, as YouTube Music's "Save to playlist" dialog lists
    /// them: the account's own, with whether each already holds them all.
    func addOptions(for videoIDs: [String]) async throws -> [YouTubePlaylistOption] {
        YouTubeParsing.addToPlaylistOptions(try await request("playlist/get_add_to_playlist", ["videoIds": videoIDs]))
    }

    /// Adds [videoIDs] at the end of one of the account's playlists, in order.
    func add(_ videoIDs: [String], toPlaylist playlistID: String) async throws {
        let answer = try await request("browse/edit_playlist", YouTubeParsing.addToPlaylistBody(videoIDs, playlistID: playlistID))
        guard answer.string("status") == "STATUS_SUCCEEDED" else {
            throw YouTubeFailure(message: "YouTube Music did not add the songs. They may be in the playlist already.")
        }
    }

    // MARK: Requests

    func request(_ endpoint: String, _ body: JSONObject, query: [(String, String)] = [],
                 credential explicit: YouTubeCredential? = nil) async throws -> JSONObject {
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
        var url = URL(string: "\(Self.origin)/youtubei/v1/\(endpoint)?prettyPrint=false")!
        if !query.isEmpty { url = url.appendingQuery(query) }
        let (data, response) = try await HTTP.session.data(for: HTTP.request(url, method: "POST", headers: headers, body: jsonData(payload)))
        guard let http = response as? HTTPURLResponse else { throw YouTubeFailure(message: "YouTube Music did not answer.") }
        if explicit == nil { keepRotatedCookies(http, url: url, sent: credential) }
        if http.statusCode == 401 { throw YouTubeFailure(message: "Google closed the session. Connect the account again.", status: "401") }
        guard (200..<300).contains(http.statusCode) else {
            // A brand-account delegation that is refused: once more as the main account.
            if http.statusCode == 403, context["user"] != nil, explicit == nil {
                let main = YouTubeCredential(cookie: credential.cookie, visitorData: credential.visitorData)
                save(main, nil)
                return try await request(endpoint, body, query: query)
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

/// [cookie] with its `PREF` cookie asking for the app's language and region, as the Android app's InnerTubeX sends it.
func playbackCookie(_ cookie: String, language: String, region: String) -> String {
    var parts = cookie.split(separator: ";").map { $0.trimmed }.filter { !$0.isEmpty }
    let index = parts.firstIndex { $0.hasPrefix("PREF=") }
    var preferences = index.map { parts[$0].dropFirst(5).split(separator: "&").map(String.init) } ?? []
    preferences.removeAll { $0.hasPrefix("hl=") || $0.hasPrefix("gl=") }
    let pref = "PREF=" + (preferences + ["hl=\(language)", "gl=\(region)"]).joined(separator: "&")
    if let index { parts[index] = pref } else { parts.append(pref) }
    return parts.joined(separator: "; ")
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
