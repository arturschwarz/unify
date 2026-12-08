// The catalogue requests, the anonymous visitor identity and the stream resolution follow the Android app,
// which follows Resona (https://github.com/code-saksham-hash/Resona, MIT, Copyright (c) 2026 Code.Saksham).
import Foundation

struct YouTubeFailure: LocalizedError {
    let message: String
    var status: String?
    var errorDescription: String? { message }
}

/// A resolved address: valid for a few hours, and only with the user agent of the client that obtained it.
struct YouTubeStream: Equatable {
    let videoID: String
    let url: URL
    let userAgent: String
    let client: String
    let contentLength: Int64
    let mimeType: String
    let expiresAt: Date
}

/// YouTube Music's catalogue through the anonymous InnerTube endpoints of music.youtube.com,
/// and audio streams through the player endpoint.
actor YouTubeMusic {
    static let shared = YouTubeMusic()

    static let browserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    static let musicClientVersion = "1.20250101.01.00"
    private static let musicAPIKey = "AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30"
    private static let songsFilter = "EgWKAQIIAWoKEAoQAxAEEAkQBQ%3D%3D"
    private static let videosFilter = "EgWKAQIQAWoKEAoQAxAEEAkQBQ%3D%3D"
    private static let visitorKey = "youtube.visitor"

    private var visitor: String? = UserDefaults.standard.string(forKey: visitorKey)
    private var streams: [String: YouTubeStream] = [:]
    private var playerScript: (path: String, script: String)?
    private var blockedUntil = Date.distantPast
    private var blockLength: TimeInterval = 15

    static var language: String { Locale.current.language.languageCode?.identifier ?? "en" }
    static var region: String {
        let code = Locale.current.region?.identifier ?? "US"
        return code.count == 2 ? code.uppercased() : "US"
    }

    private func learnVisitor(_ response: JSONObject) {
        guard let token = response.object("responseContext")?.string("visitorData"),
              let decoded = token.removingPercentEncoding, decoded != visitor else { return }
        visitor = decoded
        UserDefaults.standard.set(decoded, forKey: Self.visitorKey)
    }

    private func forgetVisitor() {
        visitor = nil
        UserDefaults.standard.removeObject(forKey: Self.visitorKey)
    }

    // MARK: Catalogue

    /// Songs first, then official uploads of artists the songs already show, as YouTube Music does.
    func search(_ query: String) async throws -> [Music] {
        let songs = try await musicRequest("search", ["query": query, "params": Self.songsFilter])
        let videos = try? await musicRequest("search", ["query": query, "params": Self.videosFilter])
        var seen = Set<String>()
        let songRows = YouTubeParsing.trackRows(songs).filter { seen.insert($0.id).inserted }
        return YouTubeParsing.mergeVideoUploads(songs: songRows, videos: videos.map(YouTubeParsing.trackRows) ?? [])
    }

    func searchSongs(_ query: String) async throws -> [Music] {
        YouTubeParsing.trackRows(try await musicRequest("search", ["query": query, "params": Self.songsFilter]))
    }

    func searchVideos(_ query: String) async throws -> [Music] {
        YouTubeParsing.trackRows(try await musicRequest("search", ["query": query, "params": Self.videosFilter]))
    }

    /// Every track of a public playlist, following its continuations.
    func playlist(_ playlistID: String, limit: Int = 5000) async throws -> [Music] {
        let id = playlistID.hasPrefix("VL") ? String(playlistID.dropFirst(2)) : playlistID
        let first = try await musicRequest("browse", ["browseId": "VL\(id)"])
        var tracks = YouTubeParsing.trackRows(first)
        guard !tracks.isEmpty else { throw YouTubeFailure(message: "This playlist is empty, private or unavailable.") }
        var seen = Set<String>()
        var token = YouTubeParsing.continuation(first, preferShelf: true)
        while let next = token, seen.insert(next).inserted, tracks.count < limit {
            let page = try await musicRequest("browse", ["continuation": next])
            let rows = YouTubeParsing.trackRows(page)
            if rows.isEmpty { break }
            tracks += rows
            token = YouTubeParsing.continuation(page, preferShelf: false)
        }
        return Array(tracks.prefix(limit))
    }

    /// When YouTube Music refuses this connection (403 or 429), more requests only extend the block:
    /// a fresh anonymous identity is tried once, then requests wait.
    private func musicRequest(_ endpoint: String, _ body: JSONObject) async throws -> JSONObject {
        let wait = blockedUntil.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(min(wait, 5) * 1_000_000_000)) }
        do {
            let answer = try await musicRequestOnce(endpoint, body)
            blockLength = 15
            return answer
        } catch let failure as YouTubeFailure where failure.status == "403" || failure.status == "429" {
            forgetVisitor()
            do {
                return try await musicRequestOnce(endpoint, body)
            } catch let again as YouTubeFailure where again.status == "403" || again.status == "429" {
                if Date() >= blockedUntil {
                    blockedUntil = Date().addingTimeInterval(blockLength)
                    blockLength = min(blockLength * 2, 120)
                }
                throw again
            }
        }
    }

    private func musicRequestOnce(_ endpoint: String, _ body: JSONObject) async throws -> JSONObject {
        var client: JSONObject = ["clientName": "WEB_REMIX", "clientVersion": Self.musicClientVersion, "hl": Self.language, "gl": Self.region]
        if let visitor { client["visitorData"] = visitor }
        var payload = body
        payload["context"] = ["client": client]
        var headers = [
            "Content-Type": "application/json", "Origin": "https://music.youtube.com", "Referer": "https://music.youtube.com/",
            "User-Agent": Self.browserAgent, "X-Goog-Api-Format-Version": "1",
        ]
        if let visitor { headers["X-Goog-Visitor-Id"] = visitor }
        let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false&key=\(Self.musicAPIKey)")!
        let data: Data
        do {
            (data, _) = try await HTTP.data(HTTP.request(url, method: "POST", headers: headers, body: jsonData(payload)), "YouTube Music")
        } catch let failure as HTTPFailure {
            throw YouTubeFailure(message: "YouTube Music answered \(failure.status.map(String.init) ?? "nothing").",
                                 status: failure.status.map(String.init))
        }
        let json = try parseJSONObject(data)
        learnVisitor(json)
        return json
    }

    // MARK: Streams

    func forgetStream(_ videoID: String) { streams[videoID] = nil }

    /// The best AAC audio format of a video, trying each client until one hands back a usable address.
    func stream(_ videoID: String, excluding excluded: Set<String> = []) async throws -> YouTubeStream {
        if excluded.isEmpty, let known = streams[videoID], known.expiresAt > Date().addingTimeInterval(600) { return known }
        let clients = YouTubeClient.all.filter { !excluded.contains($0.name) }
        guard !clients.isEmpty else { throw YouTubeFailure(message: "No client could open this track.", status: "ALL_CLIENTS_EXCLUDED") }
        let initial = visitor
        let response: JSONObject
        let client: YouTubeClient
        do {
            (response, client) = try await playerWithFallback(videoID, clients)
        } catch let failure as YouTubeFailure {
            // A gated first pass usually hands back a fresh identity: retry the chain once with it.
            var fresh = visitor != initial ? visitor : nil
            if fresh == nil, let minted = await mintVisitor(), minted != initial { fresh = minted }
            guard let fresh else { throw failure }
            visitor = fresh
            (response, client) = try await playerWithFallback(videoID, clients)
        }
        let formats = YouTubeParsing.audioFormats(response)
        guard !formats.isEmpty else { throw YouTubeFailure(message: "No playable format is available.", status: "NO_AUDIO_FORMAT") }
        let script = formats.contains { $0.url == nil } ? try? await loadPlayerScript(videoID) : nil
        var last: Error?
        for format in YouTubeParsing.preferredOrder(formats) {
            do {
                let address = try format.url ?? YouTubeDecipher.shared.playableURL(format, playerScript: script)
                guard let url = URL(string: address) else { continue }
                let expires = url.queryValue("expire").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
                    ?? Date().addingTimeInterval(5 * 3600)
                let resolved = YouTubeStream(videoID: videoID, url: url, userAgent: client.userAgent, client: client.name,
                                             contentLength: format.contentLength, mimeType: format.mimeType, expiresAt: expires)
                streams[videoID] = resolved
                return resolved
            } catch {
                last = error
            }
        }
        // This client's formats could not be unlocked: the next client may hand back plain addresses.
        if clients.count > 1 { return try await stream(videoID, excluding: excluded.union([client.name])) }
        throw last ?? YouTubeFailure(message: "No audio format could be opened.", status: "NO_AUDIO_FORMAT")
    }

    /// After the CDN refused an address, the anonymous identity that obtained it is the likely cause.
    func renewIdentity() async {
        forgetVisitor()
        if let token = await mintVisitor() {
            visitor = token
            UserDefaults.standard.set(token, forKey: Self.visitorKey)
        }
    }

    private func playerWithFallback(_ videoID: String, _ clients: [YouTubeClient]) async throws -> (JSONObject, YouTubeClient) {
        var status = "UNKNOWN"
        var reason = "No client answered."
        var timestamp: Int?
        var timestampLoaded = false
        for client in clients {
            if client.sendsSignatureTimestamp && !timestampLoaded {
                timestampLoaded = true
                if let script = try? await loadPlayerScript(videoID) {
                    timestamp = script.firstMatch("(?:signatureTimestamp|sts)\\s*[=:]\\s*(\\d{5,6})").flatMap { Int($0[1]) }
                }
            }
            let response: JSONObject
            do {
                response = try await player(videoID, client: client, timestamp: timestamp)
            } catch {
                reason = error.localizedDescription
                continue
            }
            learnVisitor(response)
            let playability = response.object("playabilityStatus")
            let current = playability?.string("status") ?? ""
            let playable = YouTubeParsing.audioFormats(response).contains { $0.url != nil || $0.signatureCipher != nil }
            if current == "OK" && playable { return (response, client) }
            status = current.isEmpty ? "UNKNOWN" : current
            reason = current == "OK" ? "This client offers no AAC format without a proof-of-origin token."
                : playability?.string("reason") ?? reason
        }
        throw YouTubeFailure(message: reason, status: status)
    }

    private func player(_ videoID: String, client: YouTubeClient, timestamp: Int?) async throws -> JSONObject {
        var headers = [
            "Content-Type": "application/json", "User-Agent": client.userAgent,
            "X-YouTube-Client-Name": client.number, "X-YouTube-Client-Version": client.version,
            "Origin": "https://www.youtube.com", "Referer": "https://www.youtube.com/",
        ]
        if let visitor { headers["X-Goog-Visitor-Id"] = visitor }
        let body = client.playerBody(videoID: videoID, signatureTimestamp: timestamp, visitorData: visitor)
        let (data, _) = try await HTTP.data(HTTP.request(client.playerURL, method: "POST", headers: headers, body: body), "YouTube player")
        return try parseJSONObject(data)
    }

    private func loadPlayerScript(_ videoID: String) async throws -> String {
        let page = URL(string: "https://www.youtube.com/watch?v=\(videoID)")!
        let (html, _) = try await HTTP.data(HTTP.request(page, headers: ["User-Agent": Self.browserAgent]), "YouTube page")
        let text = String(decoding: html, as: UTF8.self)
        if let token = text.firstMatch("\"VISITOR_DATA\":\"([^\"]+)\"")?[1] {
            visitor = token
            UserDefaults.standard.set(token, forKey: Self.visitorKey)
        }
        guard let path = text.firstMatch("\"jsUrl\"\\s*:\\s*\"(/s/player/[a-f0-9]+/[^\"]+base\\.js)\"")?[1]
            ?? text.firstMatch("(/s/player/[a-f0-9]+/player_ias\\.vflset/[^\"]+base\\.js)")?[1] else {
            throw YouTubeFailure(message: "The player script address was not found.")
        }
        if let known = playerScript, known.path == path { return known.script }
        let (script, _) = try await HTTP.data(HTTP.request(URL(string: "https://www.youtube.com\(path)")!,
                                                           headers: ["User-Agent": Self.browserAgent]), "YouTube player script")
        let source = String(decoding: script, as: UTF8.self)
        playerScript = (path, source)
        return source
    }

    private func mintVisitor() async -> String? {
        let body: JSONObject = ["context": ["client": ["clientName": "WEB", "clientVersion": YouTubeClient.web.version, "hl": "en", "gl": "US"]]]
        let request = HTTP.request(URL(static: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false"), method: "POST",
                                   headers: ["Content-Type": "application/json", "User-Agent": YouTubeClient.web.userAgent], body: jsonData(body))
        guard let (data, _) = try? await HTTP.data(request, "YouTube identity"), let json = try? parseJSONObject(data) else { return nil }
        return json.object("responseContext")?.string("visitorData")?.removingPercentEncoding
    }
}
