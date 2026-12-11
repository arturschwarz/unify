import Foundation

struct SoundCloudFailure: LocalizedError {
    let message: String
    var status: Int?
    var errorDescription: String? { message }
}

/// The SoundCloud account signed in, as its profile shows it.
struct SoundCloudAccountInfo: Equatable, Codable {
    var id: Int64
    var name: String
    var permalink: String = ""
    var photoURL: URL?
}

/// A SoundCloud session: the short-lived access token and the long-lived refresh token that renews
/// it, as the website keeps them in its `oauth_token` and `oauth_refresh_token` cookies.
struct SoundCloudSession: Equatable {
    var token: String
    var refreshToken: String?
    /// When the access token stops being accepted; nil when unknown.
    var expiresAt: Date?

    /// Renewed a minute early, so a request never leaves with a token about to run out.
    func expiresSoon(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt.addingTimeInterval(-60)
    }
}

/// A playable address for a track: a plain file or an HLS playlist, valid for a few minutes.
struct SoundCloudStream {
    let url: URL
    let hls: Bool
    let mimeType: String
}

/// SoundCloud's catalogue through the API its website uses (`api-v2.soundcloud.com`), with the
/// public client id the website's scripts carry. Signed in, the account's token goes along; a token
/// that cannot be renewed signs the account out and requests go on anonymously.
actor SoundCloud {
    static let shared = SoundCloud()

    private static let apiHost = "api-v2.soundcloud.com"
    private static let tokenURL = URL(static: "https://secure.soundcloud.com/oauth/token")
    private static let browserAgent = YouTubeMusic.browserAgent
    private static let clientIDKey = "soundcloud.clientID"
    private static let vaultAccount = "soundcloud.account"

    private var clientID: String? = UserDefaults.standard.string(forKey: clientIDKey)
    private var session: SoundCloudSession?
    private(set) var info: SoundCloudAccountInfo?
    private var tracks: [Int64: JSONObject] = [:]

    init() {
        if let saved = Keychain.loadJSON(account: Self.vaultAccount), let token = saved.string("token") {
            let expires = saved.int64("expires").flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0) / 1000) : nil }
            session = SoundCloudSession(token: token, refreshToken: saved.string("refresh"), expiresAt: expires)
            if let id = saved.int64("id"), id > 0 {
                info = SoundCloudAccountInfo(id: id, name: saved.string("name") ?? "SoundCloud", permalink: saved.string("permalink") ?? "",
                                             photoURL: saved.string("photo").flatMap(URL.init(string:)))
            }
        }
    }

    var signedIn: Bool { session != nil }

    // MARK: Catalogue

    func searchTracks(_ query: String, limit: Int = 30) async throws -> [Music] {
        try await page(api("search/tracks", [("q", query), ("limit", "\(limit)")])).items.map(\.music)
    }

    /// A playlist or album with every track, in order. Only the first rows come in full; the rest are
    /// ids read in batches.
    func playlist(_ id: Int64) async throws -> [Music] {
        let json = try await get(api("playlists/\(id)", [("representation", "full")]))
        let rows = json.objects("tracks")
        let ids = rows.compactMap { $0.int64("id") }.filter { $0 > 0 }
        var full = [Int64: JSONObject]()
        for row in rows where row["title"] != nil { if let rowID = row.int64("id") { full[rowID] = row } }
        let missing = ids.filter { full[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 50) {
            let batch = missing[start..<min(start + 50, missing.count)].map(String.init).joined(separator: ",")
            let array = try await getArray(api("tracks", [("ids", batch)]))
            for item in array { if let itemID = item.int64("id") { full[itemID] = item } }
        }
        full.values.forEach(remember)
        return ids.compactMap { full[$0].flatMap(SoundCloudParsing.track) }
    }

    // MARK: Account

    /// Checks [token] with the account's profile, then keeps it with [refreshToken].
    func connect(token: String, refreshToken: String?) async throws -> SoundCloudAccountInfo {
        guard isTokenText(token) else { throw SoundCloudFailure(message: "SoundCloud did not open a session.") }
        let json = try parseJSONObject(try await fetch(api("me", []), explicitToken: token))
        guard let id = json.int64("id"), id > 0 else { throw SoundCloudFailure(message: "SoundCloud did not open a session.") }
        let account = SoundCloudAccountInfo(id: id, name: json.string("username") ?? json.string("full_name") ?? "SoundCloud",
                                            permalink: json.string("permalink") ?? "",
                                            photoURL: SoundCloudParsing.largestImage(json.string("avatar_url")))
        info = account
        store(SoundCloudSession(token: token, refreshToken: refreshToken.flatMap { isTokenText($0) ? $0 : nil },
                                expiresAt: SoundCloudParsing.tokenExpiry(token)))
        tracks.removeAll()
        return account
    }

    func signOut() {
        session = nil
        info = nil
        tracks.removeAll()
        Keychain.delete(account: Self.vaultAccount)
    }

    private func store(_ value: SoundCloudSession) {
        session = value
        Keychain.saveJSON([
            "token": value.token, "refresh": value.refreshToken ?? "",
            "expires": Int64((value.expiresAt?.timeIntervalSince1970 ?? 0) * 1000),
            "id": info?.id ?? 0, "name": info?.name ?? "", "permalink": info?.permalink ?? "", "photo": info?.photoURL?.absoluteString ?? "",
        ], account: Self.vaultAccount)
    }

    /// The signed-in account's liked tracks, newest first, with when each was liked.
    func likes(limit: Int = 2000) async throws -> TrackList {
        guard let account = info else { throw SoundCloudFailure(message: "Sign in to SoundCloud first.") }
        let all = try await allPages(api("users/\(account.id)/track_likes", [("limit", "200")]), limit: limit)
        let tracks = all.filter { $0.music.kind == .track }
        return TrackList(tracks: tracks.map(\.music), addedAt: tracks.map(\.added), newestFirst: true)
    }

    /// The ids of every liked track: which songs show a filled heart.
    func likedTrackIDs() async throws -> Set<Int64> {
        let tracks = try await likes(limit: 5000).tracks
        return Set(tracks.compactMap { Int64($0.id.dropFirst(SoundCloudIDs.track.count)) })
    }

    /// Likes a track or takes the like back, as the website's heart does.
    func setLiked(_ trackID: Int64, _ liked: Bool) async throws {
        guard let account = info else { throw SoundCloudFailure(message: "Sign in to SoundCloud first.") }
        _ = try await fetch(api("users/\(account.id)/track_likes/\(trackID)", []), method: liked ? "PUT" : "DELETE")
    }

    /// Playlists and albums the account made or liked, as its library shows them.
    func libraryPlaylists() async throws -> [Music] {
        guard let account = info else { throw SoundCloudFailure(message: "Sign in to SoundCloud first.") }
        let library: [Music]
        do {
            library = try await allPages(api("me/library/all", [("limit", "100")]), limit: 500).map(\.music)
        } catch {
            library = try await page(api("users/\(account.id)/playlists", [("limit", "100")])).items.map(\.music)
        }
        var seen = Set<String>()
        return library.filter { $0.kind == .playlist && seen.insert($0.id).inserted }
    }

    /// Adds [trackIDs] at the end of one of the account's own playlists. Like the website, it sends the
    /// playlist's whole list of tracks back with the new ones after them. Nothing is sent unless
    /// SoundCloud gave every track the playlist has, so none can be lost.
    func add(_ trackIDs: [Int64], toPlaylist id: Int64) async throws {
        guard let account = info else { throw SoundCloudFailure(message: "Sign in to SoundCloud first.") }
        let json = try await get(api("playlists/\(id)", []))
        guard json.object("user")?.int64("id") == account.id else {
            throw SoundCloudFailure(message: "Songs can only be added to your own SoundCloud playlists.", status: 403)
        }
        let current = json.objects("tracks").compactMap { $0.int64("id") }.filter { $0 > 0 }
        guard current.count == (json.int("track_count") ?? current.count) else {
            throw SoundCloudFailure(message: "SoundCloud did not give the whole playlist, so it was left as it is.")
        }
        let body = try SoundCloudParsing.playlistUpdate(tracks: current + trackIDs)
        _ = try await fetch(api("playlists/\(id)", []), method: "PUT", body: body)
    }

    /// An item of a list, with when it was put there (likes and reposts say).
    private typealias Entry = (music: Music, added: Date?)

    private func allPages(_ first: URL, limit: Int) async throws -> [Entry] {
        var items = [Entry]()
        var current = try await page(first)
        var seen = Set<String>()
        while true {
            items += current.items
            guard items.count < limit, let next = current.next, seen.insert(next.absoluteString).inserted, !current.items.isEmpty else { break }
            guard next.host == Self.apiHost else { break }
            current = try await page(next)
        }
        return Array(items.prefix(limit))
    }

    // MARK: Streams

    /// A plain MP3 first (it seeks and starts fastest), then unencrypted HLS. Encrypted copies need
    /// DRM and previews are not the track, so neither is used.
    func stream(_ trackID: Int64) async throws -> SoundCloudStream {
        let json = try await trackJSON(trackID)
        if json.string("policy") == "BLOCK" { throw SoundCloudFailure(message: "This SoundCloud track is not available in your country.") }
        if json.bool("streamable") == false { throw SoundCloudFailure(message: "This SoundCloud track cannot be streamed.") }
        let candidates = json.object("media")?.objects("transcodings") ?? []
        let chosen = SoundCloudParsing.preferredTranscodings(candidates)
        if chosen.isEmpty {
            let snipped = !candidates.isEmpty && candidates.allSatisfy { $0.bool("snipped") == true }
            throw SoundCloudFailure(message: snipped || json.string("policy") == "SNIP"
                ? "SoundCloud only offers a preview of this track." : "SoundCloud has no stream of this track that Unify can play.")
        }
        var last: Error?
        for transcoding in chosen {
            do {
                guard var address = transcoding.string("url").flatMap(URL.init(string:)) else { continue }
                if let authorization = json.string("track_authorization") { address = address.appendingQuery([("track_authorization", authorization)]) }
                guard let url = try await get(address).string("url").flatMap(URL.init(string:)) else { continue }
                let format = transcoding.object("format")
                return SoundCloudStream(url: url, hls: format?.string("protocol") == "hls", mimeType: format?.string("mime_type") ?? "")
            } catch {
                last = error
            }
        }
        throw last ?? SoundCloudFailure(message: "The audio of this SoundCloud track could not be opened.")
    }

    func forget(_ trackID: Int64) { tracks[trackID] = nil }

    private func trackJSON(_ id: Int64) async throws -> JSONObject {
        if let known = tracks[id], known["media"] != nil { return known }
        let json = try await get(api("tracks/\(id)", []))
        remember(json)
        return json
    }

    private func remember(_ json: JSONObject) {
        if let id = json.int64("id"), id > 0, json["media"] != nil { tracks[id] = json }
    }

    // MARK: Requests

    private func api(_ path: String, _ query: [(String, String)]) -> URL {
        let url = URL(string: "https://\(Self.apiHost)/\(path)")!
        return query.isEmpty ? url : url.appendingQuery(query)
    }

    private func page(_ url: URL) async throws -> (items: [Entry], next: URL?) {
        let json = try await get(url.appendingQuery([("linked_partitioning", "1")]))
        var seen = Set<String>()
        let items = json.objects("collection").compactMap { row -> Entry? in
            // Profile and library lists wrap each entity with what kind of post it is.
            let entity = row.object("track") ?? row.object("playlist") ?? row.object("system_playlist") ?? row
            if entity.string("kind") == "track" { remember(entity) }
            return SoundCloudParsing.item(entity).map { ($0, SoundCloudParsing.addedDate(row)) }
        }.filter { seen.insert($0.music.id).inserted }
        let next = json.string("next_href").flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil }
        return (items, next)
    }

    private func get(_ url: URL) async throws -> JSONObject { try parseJSONObject(try await fetch(url)) }

    private func getArray(_ url: URL) async throws -> [JSONObject] {
        let data = try await fetch(url)
        return (try JSONSerialization.jsonObject(with: data) as? [Any])?.compactMap { $0 as? JSONObject } ?? []
    }

    /// Sends the request with the current client id, and with a fresh one if SoundCloud refused it.
    /// A refused access token is renewed once with the refresh token; a session that cannot be renewed
    /// is over, and the request goes on anonymously. [explicitToken] is a token being checked: its
    /// refusal is the answer.
    private func fetch(_ url: URL, explicitToken: String? = nil, method: String = "GET", body: Data? = nil) async throws -> Data {
        var refreshed = false
        var renewed = false
        var auth: String?
        if let explicitToken { auth = explicitToken } else { auth = await currentToken() }
        while true {
            let id = try await clientID(refresh: refreshed)
            var headers = ["User-Agent": Self.browserAgent, "Accept": "application/json",
                           "Origin": "https://soundcloud.com", "Referer": "https://soundcloud.com/"]
            if let auth { headers["Authorization"] = "OAuth \(auth)" }
            if body != nil { headers["Content-Type"] = "application/json" }
            let request = HTTP.request(url.appendingQuery([("client_id", id)]), method: method, headers: headers, body: body)
            let (data, response) = try await HTTP.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return data }
            if status == 401, let token = auth {
                if explicitToken != nil { throw SoundCloudFailure(message: "SoundCloud did not accept this sign-in.", status: 401) }
                if !renewed {
                    renewed = true
                    auth = try await renew(rejected: token)
                    continue
                }
            }
            if (status == 401 || status == 403) && !refreshed {
                refreshed = true
                continue
            }
            if status == 401, auth != nil {
                auth = nil
                continue
            }
            throw SoundCloudFailure(message: status == 404 ? "SoundCloud does not have this anymore."
                : status == 429 ? "SoundCloud asks to try again later." : "SoundCloud answered \(status).", status: status)
        }
    }

    /// The access token to send, renewed first when it has run out. A renewal that fails for want of
    /// a network sends the old one: SoundCloud's answer then decides.
    private func currentToken() async -> String? {
        guard let current = session else { return nil }
        guard current.refreshToken != nil, current.expiresSoon() else { return current.token }
        return (try? await renew(rejected: current.token)) ?? current.token
    }

    /// A new pair from the refresh token. The account is signed out only when the refresh token itself
    /// is refused (400/401), never on a network failure.
    private func renew(rejected: String) async throws -> String? {
        guard let current = session else { return nil }
        if current.token != rejected { return current.token }
        guard let refresh = current.refreshToken else {
            signOut()
            return nil
        }
        let client: String
        if let issued = SoundCloudParsing.tokenClaims(current.token)?.string("client_id") {
            client = issued
        } else {
            client = try await clientID(refresh: false)
        }
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "client_id", value: client), URLQueryItem(name: "grant_type", value: "refresh_token"),
                           URLQueryItem(name: "refresh_token", value: refresh)]
        let body = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let request = HTTP.request(Self.tokenURL, method: "POST", headers: [
            "Content-Type": "application/x-www-form-urlencoded", "User-Agent": Self.browserAgent, "Accept": "application/json",
            "Origin": "https://soundcloud.com", "Referer": "https://soundcloud.com/",
        ], body: body)
        let (data, response) = try await HTTP.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401 {
            signOut()
            return nil
        }
        guard (200..<300).contains(status) else { throw SoundCloudFailure(message: "SoundCloud did not renew the session (\(status)).", status: status) }
        var renewed = try SoundCloudParsing.tokenAnswer(try parseJSONObject(data))
        if renewed.refreshToken == nil { renewed.refreshToken = refresh }
        store(renewed)
        return renewed.token
    }

    /// The website's public client id, read from its scripts once and kept until SoundCloud refuses it.
    private func clientID(refresh: Bool) async throws -> String {
        if !refresh, let clientID { return clientID }
        let (page, _) = try await HTTP.data(HTTP.request(URL(static: "https://soundcloud.com/"), headers: ["User-Agent": Self.browserAgent]), "SoundCloud")
        let html = String(decoding: page, as: UTF8.self)
        let regex = try NSRegularExpression(pattern: "<script[^>]+src=\"(https://a-v2\\.sndcdn\\.com/assets/[^\"]+\\.js)\"")
        let scripts = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap {
            Range($0.range(at: 1), in: html).map { String(html[$0]) }
        }
        // The id is in one of the last bundles; reading from the end finds it in one or two requests.
        for script in scripts.reversed() {
            guard let url = URL(string: script),
                  let (data, _) = try? await HTTP.data(HTTP.request(url, headers: ["User-Agent": Self.browserAgent]), "SoundCloud script"),
                  let found = SoundCloudParsing.clientID(in: String(decoding: data, as: UTF8.self)) else { continue }
            clientID = found
            UserDefaults.standard.set(found, forKey: Self.clientIDKey)
            return found
        }
        throw SoundCloudFailure(message: "SoundCloud could not be reached.")
    }

    private func isTokenText(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x21...0x7e).contains($0.value) }
    }
}

enum SoundCloudParsing {
    static func clientID(in script: String) -> String? {
        script.firstMatch("client_id\\s*[:=]\\s*\"?([0-9A-Za-z]{32})\\b")?[1]
    }

    /// Plain MP3 first, then HLS (AAC, then Opus, then MP3); never an encrypted copy or a preview.
    static func preferredTranscodings(_ transcodings: [JSONObject]) -> [JSONObject] {
        func proto(_ item: JSONObject) -> String { item.object("format")?.string("protocol") ?? "" }
        func mime(_ item: JSONObject) -> String { item.object("format")?.string("mime_type") ?? "" }
        func rank(_ item: JSONObject) -> Int {
            if proto(item) == "progressive" { return 0 }
            if mime(item).hasPrefix("audio/mp4") { return 1 }
            if mime(item).contains("opus") { return 2 }
            return 3
        }
        return transcodings
            .filter { ($0.string("url") ?? "").hasPrefix("https://") && $0.bool("snipped") != true }
            .filter { proto($0) == "progressive" || proto($0) == "hls" }
            // Opus in HLS is not something AVFoundation plays.
            .filter { !(proto($0) == "hls" && mime($0).contains("opus")) }
            .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// When a list row put its entity there. A row that is the entity itself carries the upload's
    /// date, which is not that.
    static func addedDate(_ row: JSONObject) -> Date? {
        guard row["track"] != nil || row["playlist"] != nil, let text = row.string("created_at") else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }

    static func item(_ json: JSONObject) -> Music? {
        switch json.string("kind") {
        case "track": track(json)
        case "playlist", "system-playlist": playlist(json)
        default: nil
        }
    }

    static func track(_ json: JSONObject) -> Music? {
        guard let id = json.int64("id"), id > 0, let title = json.string("title") else { return nil }
        let user = json.object("user")
        let publisher = json.object("publisher_metadata")
        let artist = publisher?.string("artist") ?? user?.string("username") ?? ""
        let duration = json.int("full_duration").flatMap { $0 > 0 ? $0 : nil } ?? json.int("duration") ?? 0
        return Music(id: "\(SoundCloudIDs.track)\(id)", title: title, subtitle: artist, kind: .track,
                     imageURL: largestImage(json.string("artwork_url") ?? user?.string("avatar_url")),
                     durationMs: duration, album: publisher?.string("album_title") ?? "")
    }

    static func playlist(_ json: JSONObject) -> Music? {
        guard let id = json.int64("id"), id > 0 else { return nil }
        let count = json.int("track_count") ?? 0
        return Music(id: "\(SoundCloudIDs.playlist)\(id)", title: json.string("title") ?? "Playlist",
                     subtitle: json.object("user")?.string("username") ?? "", kind: .playlist,
                     imageURL: largestImage(json.string("artwork_url")), note: count > 0 ? formatSongCount(count) : "",
                     owner: json.object("user")?.int64("id").map(String.init))
    }

    /// The body of `PUT playlists/{id}` that sets a playlist's tracks, in order.
    static func playlistUpdate(tracks: [Int64]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["playlist": ["tracks": tracks]])
    }

    /// SoundCloud serves a 100 px picture by default; the same address with `t500x500` is the large one.
    static func largestImage(_ url: String?) -> URL? {
        guard let url, url.hasPrefix("https://") else { return nil }
        return URL(string: url.replacingOccurrences(of: "-large.", with: "-t500x500."))
    }

    /// The claims of a JWT access token, or nil when the token is opaque.
    static func tokenClaims(_ token: String) -> JSONObject? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        return Data(base64Encoded: payload).flatMap { try? parseJSONObject($0) }
    }

    static func tokenExpiry(_ token: String) -> Date? {
        tokenClaims(token)?.int64("exp").flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
    }

    /// The answer of `secure.soundcloud.com/oauth/token`: a new access token, often a new refresh token.
    static func tokenAnswer(_ json: JSONObject, now: Date = Date()) throws -> SoundCloudSession {
        guard let token = json.string("access_token") else { throw SoundCloudFailure(message: "SoundCloud did not renew the session.") }
        let lifetime = json.int64("expires_in").flatMap { $0 > 0 ? now.addingTimeInterval(Double($0)) : nil }
        return SoundCloudSession(token: token, refreshToken: json.string("refresh_token"), expiresAt: lifetime ?? tokenExpiry(token))
    }
}
