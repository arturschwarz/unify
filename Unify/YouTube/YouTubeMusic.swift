// The catalogue requests, the anonymous visitor identity and the stream resolution follow the Android app,
// which follows Resona (https://github.com/code-saksham-hash/Resona, MIT, Copyright (c) 2026 Code.Saksham).
import Foundation
import os

struct YouTubeFailure: LocalizedError {
    let message: String
    var status: String?
    var errorDescription: String? { message }

    /// YouTube asks this connection to prove it is no bot: it refuses anonymous playback, for any
    /// client and identity, and more requests only prolong that.
    static let botCheck = "BOT_CHECK"

    /// Why neither the anonymous clients nor the account could open a song. A proof-of-origin token that
    /// could not be made is said as such: it is why the account's address could not be used.
    static func explained(_ failure: YouTubeFailure, accountFailure: Error) -> YouTubeFailure {
        if accountFailure is PoTokenFailure {
            return YouTubeFailure(message: "YouTube gives this song’s audio only with a proof-of-origin token, and Unify could not make one: "
                                      + accountFailure.localizedDescription, status: failure.status)
        }
        return YouTubeFailure(message: "\(failure.message) Your YouTube account could not open it either: \(accountFailure.localizedDescription)",
                              status: failure.status)
    }

    static func isBotCheck(reason: String) -> Bool { reason.localizedCaseInsensitiveContains("not a bot") }

    static var refused: YouTubeFailure {
        YouTubeFailure(message: "YouTube is refusing playback from this connection (“confirm you’re not a bot”). Try again later or on another network.",
                       status: botCheck)
    }
}

/// The part of a YouTube video to stream: its sound, or its picture alone (for the large player).
enum YouTubeMedia: Hashable {
    case audio
    case video(maxHeight: Int)

    var suffix: String { self == .audio ? "" : "#video" }

    /// The formats of a player answer that carry this part, best first.
    func formats(_ response: JSONObject) -> [YouTubeFormat] {
        switch self {
        case .audio: YouTubeParsing.preferredOrder(YouTubeParsing.audioFormats(response))
        case .video(let maxHeight): YouTubeParsing.preferredVideo(YouTubeParsing.videoFormats(response), maxHeight: maxHeight)
        }
    }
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
    /// What a web client's address is read with besides the user agent; for the account, its cookie.
    var headers: [String: String] = [:]
}

/// YouTube Music's catalogue through the anonymous InnerTube endpoints of music.youtube.com,
/// and audio and video streams through the player endpoint.
actor YouTubeMusic {
    static let shared = YouTubeMusic()

    static let browserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    static let musicClientVersion = "1.20250101.01.00"
    private static let musicAPIKey = "AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30"
    private static let songsFilter = "EgWKAQIIAWoKEAoQAxAEEAkQBQ%3D%3D"
    private static let videosFilter = "EgWKAQIQAWoKEAoQAxAEEAkQBQ%3D%3D"
    private static let playlistsFilter = "EgWKAQIoAWoKEAoQAxAEEAkQBQ%3D%3D"
    private static let visitorKey = "youtube.visitor"

    private var visitor: String? = UserDefaults.standard.string(forKey: visitorKey)
    private var streams: [String: YouTubeStream] = [:]
    /// The latest player answers, one request each: the audio and the picture of a video share one.
    private var answers: [String: Task<(JSONObject, YouTubeClient), Error>] = [:]
    var musicVideoChecks: [String: Task<Bool, Error>] = [:]
    /// The token each attested answer's stream addresses carry, by video and client.
    private var streamTokens: [String: String] = [:]
    /// While YouTube refuses anonymous clients, the attested ones are asked first.
    private var attestFirstUntil = Date.distantPast
    /// The identity the loaded token page is bound to, kept so the page serves many videos.
    private var attestedVisitor: String?
    private var playerScriptAt = Date.distantPast
    private var solverScript: (path: String, script: String, read: Date)?
    /// Audio addresses being resolved, so the player and the picture's loader share one resolution.
    private var audioLoads: [String: Task<YouTubeStream, Error>] = [:]
    /// The account's player answers: the audio and the picture of a video come from one request.
    private var accountAnswers: [String: Task<AccountAnswer, Error>] = [:]
    private static let log = Logger(subsystem: appIdentifier, category: "playback")
    private static let accountTracksKey = "youtube.accountTracks"
    /// Tracks that opened only with the account, asked that way first (the Android app's `needsAccount`).
    private var accountTracks = UserDefaults.standard.stringArray(forKey: accountTracksKey) ?? []
    /// Which videos have a music video, as far as asked.
    var musicVideos: [String: Bool] = [:]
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

    /// The public playlists a search for [query] finds.
    func searchPlaylists(_ query: String) async throws -> [Music] {
        YouTubeParsing.playlistRows(try await musicRequest("search", ["query": query, "params": Self.playlistsFilter]))
    }

    /// The artists credited by the songs a search for [query] finds, with their YouTube Music pages.
    func searchArtistLinks(_ query: String) async throws -> [YouTubeParsing.ArtistLink] {
        YouTubeParsing.artistLinks(try await musicRequest("search", ["query": query, "params": Self.songsFilter]))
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
    func musicRequest(_ endpoint: String, _ body: JSONObject, query: [(String, String)] = []) async throws -> JSONObject {
        let wait = blockedUntil.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(min(wait, 5) * 1_000_000_000)) }
        do {
            let answer = try await musicRequestOnce(endpoint, body, query: query)
            blockLength = 15
            return answer
        } catch let failure as YouTubeFailure where failure.status == "403" || failure.status == "429" {
            forgetVisitor()
            do {
                return try await musicRequestOnce(endpoint, body, query: query)
            } catch let again as YouTubeFailure where again.status == "403" || again.status == "429" {
                if Date() >= blockedUntil {
                    blockedUntil = Date().addingTimeInterval(blockLength)
                    blockLength = min(blockLength * 2, 120)
                }
                throw again
            }
        }
    }

    private func musicRequestOnce(_ endpoint: String, _ body: JSONObject, query: [(String, String)]) async throws -> JSONObject {
        var client: JSONObject = ["clientName": "WEB_REMIX", "clientVersion": Self.musicClientVersion, "hl": Self.language, "gl": Self.region]
        if let visitor { client["visitorData"] = visitor }
        var payload = body
        payload["context"] = ["client": client]
        var headers = [
            "Content-Type": "application/json", "Origin": "https://music.youtube.com", "Referer": "https://music.youtube.com/",
            "User-Agent": Self.browserAgent, "X-Goog-Api-Format-Version": "1",
        ]
        if let visitor { headers["X-Goog-Visitor-Id"] = visitor }
        var url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false&key=\(Self.musicAPIKey)")!
        if !query.isEmpty { url = url.appendingQuery(query) }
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

    func forgetStream(_ videoID: String, media: YouTubeMedia = .audio) {
        streams[videoID + media.suffix] = nil
        answers[videoID] = nil
        accountAnswers[videoID] = nil
    }

    /// The best AAC audio format of a video (or, for its picture, H.264 format), trying each client
    /// until one hands back a usable address.
    func stream(_ videoID: String, media: YouTubeMedia = .audio, excluding excluded: Set<String> = []) async throws -> YouTubeStream {
        let key = videoID + media.suffix
        if excluded.isEmpty, let known = streams[key], known.expiresAt > Date().addingTimeInterval(600) { return known }
        if media == .audio, excluded.isEmpty {
            if let running = audioLoads[videoID] { return try await running.value }
            let load = Task { try await self.resolveStream(videoID, media: .audio, excluding: []) }
            audioLoads[videoID] = load
            defer { audioLoads[videoID] = nil }
            return try await load.value
        }
        return try await resolveStream(videoID, media: media, excluding: excluded)
    }

    private func resolveStream(_ videoID: String, media: YouTubeMedia, excluding excluded: Set<String>) async throws -> YouTubeStream {
        // Signed in, the audio is asked as the Android app does: anonymously first, then with the account.
        var accountFailure: Error?
        if media == .audio, await YouTubeAccount.shared.canPlay,
           let signedIn = try await signedInStream(videoID, excluding: excluded, accountFailure: &accountFailure) {
            streams[videoID + media.suffix] = signedIn
            return signedIn
        }
        do {
            return try await anonymousStream(videoID, media: media, excluding: excluded)
        } catch let failure as YouTubeFailure where excluded.isEmpty && failure.status != YouTubeFailure.botCheck {
            // Both routes failed: the reason names the account's too, which is often the one to fix.
            guard let accountFailure else { throw failure }
            throw YouTubeFailure.explained(failure, accountFailure: accountFailure)
        }
    }

    private func anonymousStream(_ videoID: String, media: YouTubeMedia, excluding excluded: Set<String>) async throws -> YouTubeStream {
        let key = videoID + media.suffix
        // The picture takes the route the audio took (the Android app asks for pictures anonymously only).
        if media != .audio, await YouTubeAccount.shared.canPlay {
            _ = try? await stream(videoID)
            if accountTracks.contains(videoID) {
                let picture = try await accountStream(videoID, media: media, excluding: excluded)
                streams[key] = picture
                return picture
            }
        }
        let clients = YouTubeClient.all.filter { !excluded.contains($0.name) }
        guard !clients.isEmpty else { throw YouTubeFailure(message: "No client could open this track.", status: "ALL_CLIENTS_EXCLUDED") }
        var (response, client) = excluded.isEmpty ? try await answer(videoID) : try await resolve(videoID, clients, media: media)
        // The shared answer was chosen for its audio: another client may be needed for the picture.
        if media != .audio, media.formats(response).isEmpty { (response, client) = try await resolve(videoID, clients, media: media) }
        if let stream = try await open(response, client: client, videoID: videoID, media: media) {
            streams[key] = stream
            return stream
        }
        // This client's formats could not be unlocked: the next client may hand back plain addresses.
        if clients.count > 1 { return try await self.stream(videoID, media: media, excluding: excluded.union([client.name])) }
        throw YouTubeFailure(message: "No format could be opened.", status: "NO_FORMAT")
    }

    /// The address of the answer's best format that can be opened, or nil when none can.
    private func open(_ response: JSONObject, client: YouTubeClient, videoID: String, media: YouTubeMedia) async throws -> YouTubeStream? {
        let formats = media.formats(response)
        guard !formats.isEmpty else { throw YouTubeFailure(message: "No playable format is available.", status: "NO_FORMAT") }
        let script = client.attested || formats.contains { $0.url == nil } ? try? await loadPlayerScript(videoID) : nil
        for format in formats {
            do {
                var address = try format.url ?? YouTubeDecipher.shared.playableURL(format, playerScript: script)
                if client.attested, let token = streamTokens[videoID + client.name] {
                    // A web address given whole still has its throttling parameter to transform.
                    if format.url != nil { address = try YouTubeDecipher.shared.unthrottled(address, playerScript: script) }
                    address = Self.adding(streamToken: token, to: address)
                }
                guard let url = URL(string: address) else { continue }
                let expires = url.queryValue("expire").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
                    ?? Date().addingTimeInterval(5 * 3600)
                return YouTubeStream(videoID: videoID, url: url, userAgent: client.userAgent, client: client.name,
                                     contentLength: format.contentLength, mimeType: format.mimeType, expiresAt: expires)
            } catch {
                continue
            }
        }
        return nil
    }

    /// The player answer for [videoID], asked once however many want it at the same time.
    private func answer(_ videoID: String) async throws -> (JSONObject, YouTubeClient) {
        if let known = answers[videoID] { return try await known.value }
        let request = Task { try await resolve(videoID, YouTubeClient.all, media: .audio) }
        if answers.count >= 4 { answers.removeAll() }
        answers[videoID] = request
        do {
            return try await request.value
        } catch {
            answers[videoID] = nil
            throw error
        }
    }

    /// A player answer from the anonymous clients, or, when YouTube puts its bot check on them, from a
    /// web client vouched for by a proof-of-origin token. [excluded] clients are left out of both.
    private func resolve(_ videoID: String, _ clients: [YouTubeClient], media: YouTubeMedia) async throws -> (JSONObject, YouTubeClient) {
        guard UserDefaults.standard.bool(forKey: Preferences.poTokens) else {
            return try await anonymous(videoID, clients, media: media)
        }
        let attesting = YouTubeClient.attesting.filter { web in clients.contains { $0.name == web.name } || clients.count == YouTubeClient.all.count }
        if Date() < attestFirstUntil, let answer = try? await attested(videoID, attesting, media: media) { return answer }
        do {
            return try await anonymous(videoID, clients, media: media)
        } catch let failure as YouTubeFailure where failure.status == YouTubeFailure.botCheck {
            guard let answer = try? await attested(videoID, attesting, media: media) else { throw failure }
            attestFirstUntil = Date().addingTimeInterval(1800)
            return answer
        }
    }

    private func attested(_ videoID: String, _ clients: [YouTubeClient], media: YouTubeMedia) async throws -> (JSONObject, YouTubeClient) {
        guard !clients.isEmpty else { throw YouTubeFailure.refused }
        let script = try await loadPlayerScript(videoID)
        let timestamp = script.firstMatch("(?:signatureTimestamp|sts)\\s*[=:]\\s*(\\d{5,6})").flatMap { Int($0[1]) }
        var identity = attestedVisitor ?? visitor
        if identity == nil { identity = await mintVisitor() }
        guard let identity else { throw YouTubeFailure.refused }
        attestedVisitor = identity
        let tokens = try await PoTokens.shared.pair(videoID: videoID, visitor: identity)
        var refusal = YouTubeFailure.refused
        for client in clients {
            let response = try await player(videoID, client: client, timestamp: timestamp, visitorData: identity, poToken: tokens.session)
            let playability = response.object("playabilityStatus")
            if playability?.string("status") == "OK",
               media.formats(response).contains(where: { $0.url != nil || $0.signatureCipher != nil }) {
                streamTokens[videoID + client.name] = tokens.video
                return (response, client)
            }
            let reason = playability?.string("reason") ?? "No stream address for \(client.name)."
            if !YouTubeFailure.isBotCheck(reason: reason) { refusal = YouTubeFailure(message: reason, status: playability?.string("status")) }
        }
        // The identity may be what is refused: the next attempt starts with another.
        attestedVisitor = nil
        throw refusal
    }

    static func adding(streamToken: String, to address: String) -> String {
        let encoded = streamToken.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? streamToken
        return address + (address.contains("?") ? "&" : "?") + "pot=" + encoded
    }

    private func anonymous(_ videoID: String, _ clients: [YouTubeClient], media: YouTubeMedia) async throws -> (JSONObject, YouTubeClient) {
        let initial = visitor
        do {
            return try await playerWithFallback(videoID, clients, media: media)
        } catch let failure as YouTubeFailure where failure.status != YouTubeFailure.botCheck {
            // A gated first pass usually hands back a fresh identity: retry the chain once with it.
            var fresh = visitor != initial ? visitor : nil
            if fresh == nil, let minted = await mintVisitor(), minted != initial { fresh = minted }
            guard let fresh else { throw failure }
            visitor = fresh
            return try await playerWithFallback(videoID, clients, media: media)
        }
    }

    // MARK: With the account

    /// The CDN refused an anonymous address while signed in: this track is asked with the account.
    func askWithAccount(_ videoID: String) async {
        if await YouTubeAccount.shared.canPlay { remember(accountTrack: videoID) }
    }

    /// The headers the Android app's InnerTubeX reads a web client's stream with: the page it plays on, and the
    /// account's cookie.
    static func mediaHeaders(client: String, cookie: String) -> [String: String] {
        let page = switch client {
        case "WEB_REMIX": "https://music.youtube.com"
        case "MWEB": "https://m.youtube.com"
        case "WEB_CREATOR": "https://studio.youtube.com"
        default: "https://www.youtube.com"
        }
        return ["Accept": "*/*", "Accept-Language": "\(language)-\(region),\(language);q=0.9", "Origin": page, "Referer": "\(page)/",
                "Cookie": cookie]
    }

    private func remember(accountTrack videoID: String) {
        guard !accountTracks.contains(videoID) else { return }
        accountTracks = Array(accountTracks.suffix(499)) + [videoID]
        UserDefaults.standard.set(accountTracks, forKey: Self.accountTracksKey)
    }

    /// The first anonymous client's stream, or the account's. Nil when neither could, for the ordinary
    /// clients to try; a bot check refused by both ends here, since the others would be refused too.
    private func signedInStream(_ videoID: String, excluding excluded: Set<String>, accountFailure: inout Error?) async throws -> YouTubeStream? {
        var anonymousRefusal: YouTubeFailure?
        let first = YouTubeClient.all[0]
        if !excluded.contains(first.name), !accountTracks.contains(videoID) {
            do {
                let request = Task { try await playerWithFallback(videoID, [first], media: .audio) }
                answers[videoID] = request
                let (response, client) = try await request.value
                if let stream = try await open(response, client: client, videoID: videoID, media: .audio) { return stream }
            } catch {
                answers[videoID] = nil
                anonymousRefusal = error as? YouTubeFailure
            }
        }
        do {
            let stream = try await accountStream(videoID, excluding: excluded)
            remember(accountTrack: videoID)
            return stream
        } catch {
            Self.log.notice("account playback failed: \(error.localizedDescription, privacy: .public)")
            accountFailure = error
            if anonymousRefusal?.status == YouTubeFailure.botCheck {
                throw YouTubeFailure(message: "\(YouTubeFailure.refused.message) Your account did not help: \(error.localizedDescription)",
                                     status: YouTubeFailure.botCheck)
            }
            return nil
        }
    }

    /// A player answer for the signed-in listener, with what its addresses need to be used.
    private struct AccountAnswer: @unchecked Sendable {
        let response: JSONObject
        let client: YouTubeClient
        let cookie: String
        let script: String
        let identity: String?
        /// The video-bound token minted with the one the request carried, for the stream addresses.
        let streamToken: String?
    }

    private func accountStream(_ videoID: String, media: YouTubeMedia = .audio, excluding excluded: Set<String>) async throws -> YouTubeStream {
        let answer = try await accountAnswer(videoID, excluding: excluded)
        let client = answer.client
        guard let format = media.formats(answer.response).first(where: { ScrambledAddress($0) != nil }),
              let scrambled = ScrambledAddress(format) else {
            throw YouTubeFailure(message: "\(client.name) gave no address for this track.", status: "NO_FORMAT")
        }
        let solutions = try await YouTubeSolver.shared.solve(
            playerScript: answer.script, n: scrambled.n.map { [$0] } ?? [], signatures: scrambled.signature.map { [$0] } ?? [])
        guard var address = scrambled.solved(solutions) else { throw YouTubeFailure(message: "The address could not be unscrambled.") }
        if client.needsStreamToken {
            var token = answer.streamToken
            if token == nil, let identity = answer.identity {
                token = try await PoTokens.shared.pair(videoID: videoID, visitor: identity,
                                                       cookie: await YouTubeAccount.shared.pageCookie).video
            }
            if let token { address = Self.adding(streamToken: token, to: address) }
        }
        // The account's cookie goes to YouTube's media servers only.
        guard let url = URL(string: address), url.scheme == "https", url.host?.hasSuffix(".googlevideo.com") == true else {
            throw YouTubeFailure(message: "The stream address is not one of YouTube's media servers.")
        }
        let expires = url.queryValue("expire").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
            ?? Date().addingTimeInterval(5 * 3600)
        let part = media == .audio ? "audio" : "picture"
        Self.log.notice("account \(client.name, privacy: .public): \(part, privacy: .public) address with signature \(scrambled.signature != nil), n \(scrambled.n != nil), token \(client.needsStreamToken)")
        return YouTubeStream(videoID: videoID, url: url, userAgent: client.userAgent, client: client.name,
                             contentLength: format.contentLength, mimeType: format.mimeType, expiresAt: expires,
                             headers: Self.mediaHeaders(client: client.name, cookie: answer.cookie))
    }

    /// The first of the account's clients that opens the track, asked once however many want it.
    private func accountAnswer(_ videoID: String, excluding excluded: Set<String>) async throws -> AccountAnswer {
        if excluded.isEmpty, let known = accountAnswers[videoID] { return try await known.value }
        let request = Task { try await self.askAccount(videoID, excluding: excluded) }
        if accountAnswers.count >= 4 { accountAnswers.removeAll() }
        accountAnswers[videoID] = request
        do {
            return try await request.value
        } catch {
            accountAnswers[videoID] = nil
            throw error
        }
    }

    private func askAccount(_ videoID: String, excluding excluded: Set<String>) async throws -> AccountAnswer {
        let script = try await loadSolverScript(videoID)
        let timestamp = script.firstMatch("(?:signatureTimestamp|sts)\\s*[=:]\\s*(\\d{5,6})").flatMap { Int($0[1]) }
        var identity = await YouTubeAccount.shared.visitorData ?? visitor
        if identity == nil { identity = await mintVisitor() }
        var last: Error = YouTubeFailure(message: "No client could open this track with your account.")
        // As the Android app does: the web clients' request carries the visitor-bound token, and the
        // stream addresses the video-bound one minted with it. Without the first, YouTube serves an
        // address only for about the first minute of the media.
        var tokens: PoTokens.Pair?
        var minted = false
        for client in YouTubeClient.account where !excluded.contains(client.name) {
            do {
                if client.needsStreamToken, !minted, let identity {
                    minted = true
                    do {
                        tokens = try await PoTokens.shared.pair(videoID: videoID, visitor: identity,
                                                                cookie: await YouTubeAccount.shared.pageCookie)
                    } catch {
                        Self.log.notice("account: no proof-of-origin token: \(error.localizedDescription, privacy: .public)")
                    }
                }
                let token = client.needsStreamToken ? tokens : nil
                let (response, cookie) = try await YouTubeAccount.shared.player(
                    videoID, client: client, signatureTimestamp: timestamp, visitorData: identity, poToken: token?.session)
                let status = response.object("playabilityStatus")
                let formats = YouTubeMedia.audio.formats(response).filter { ScrambledAddress($0) != nil }
                let outcome = "\(client.name): \(status?.string("status") ?? "?") \(status?.string("reason") ?? ""), \(formats.count) audio formats, request token \(token != nil)"
                Self.log.notice("account \(outcome, privacy: .public)")
                guard status?.string("status") == "OK", !formats.isEmpty else {
                    throw YouTubeFailure(message: status?.string("reason") ?? "\(client.name) gave no audio address.",
                                         status: status?.string("status"))
                }
                return AccountAnswer(response: response, client: client, cookie: cookie, script: script, identity: identity,
                                     streamToken: token?.video)
            } catch {
                last = error
            }
        }
        throw last
    }

    /// After the CDN refused an address, the anonymous identity that obtained it is the likely cause.
    func renewIdentity() async {
        forgetVisitor()
        if let token = await mintVisitor() {
            visitor = token
            UserDefaults.standard.set(token, forKey: Self.visitorKey)
        }
    }

    private func playerWithFallback(_ videoID: String, _ clients: [YouTubeClient], media: YouTubeMedia) async throws -> (JSONObject, YouTubeClient) {
        var status = "UNKNOWN"
        var reason = "No client answered."
        var timestamp: Int?
        var timestampLoaded = false
        var botChecks = 0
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
            let playable = media.formats(response).contains { $0.url != nil || $0.signatureCipher != nil }
            if current == "OK" && playable { return (response, client) }
            status = current.isEmpty ? "UNKNOWN" : current
            reason = current == "OK" ? "YouTube gave no audio address without a proof-of-origin token."
                : playability?.string("reason") ?? reason
            if YouTubeFailure.isBotCheck(reason: reason) {
                botChecks += 1
                // The other clients get the same answer: asking them all would only prolong it.
                if botChecks == 3 { throw YouTubeFailure.refused }
            }
        }
        throw botChecks > 0 ? YouTubeFailure.refused : YouTubeFailure(message: reason, status: status)
    }

    private func player(_ videoID: String, client: YouTubeClient, timestamp: Int?, visitorData: String? = nil,
                        poToken: String? = nil) async throws -> JSONObject {
        let visitor = visitorData ?? self.visitor
        var headers = [
            "Content-Type": "application/json", "User-Agent": client.userAgent,
            "X-YouTube-Client-Name": client.number, "X-YouTube-Client-Version": client.version,
            "Origin": "https://www.youtube.com", "Referer": "https://www.youtube.com/",
        ]
        if let visitor { headers["X-Goog-Visitor-Id"] = visitor }
        let body = client.playerBody(videoID: videoID, signatureTimestamp: timestamp, visitorData: visitor, poToken: poToken)
        let (data, _) = try await HTTP.data(HTTP.request(client.playerURL, method: "POST", headers: headers, body: body), "YouTube player")
        return try parseJSONObject(data)
    }

    private func loadPlayerScript(_ videoID: String) async throws -> String {
        // The script changes a few times a week: the page naming it is not read again for each track.
        if let known = playerScript, Date().timeIntervalSince(playerScriptAt) < 3600 { return known.script }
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
        playerScriptAt = Date()
        if let known = playerScript, known.path == path { return known.script }
        let (script, _) = try await HTTP.data(HTTP.request(URL(string: "https://www.youtube.com\(path)")!,
                                                           headers: ["User-Agent": Self.browserAgent]), "YouTube player script")
        let source = String(decoding: script, as: UTF8.self)
        playerScript = (path, source)
        return source
    }

    /// The player script in the variant the Android app's InnerTubeX solves: the page names whichever variant it
    /// was served, and the solver finds nothing in some of them.
    static func solverVariant(of path: String) -> String? {
        path.firstMatch("^/s/player/([a-zA-Z0-9_-]+)/").map { "/s/player/\($0[1])/player_ias.vflset/en_GB/base.js" }
    }

    private func loadSolverScript(_ videoID: String) async throws -> String {
        if let known = solverScript, Date().timeIntervalSince(known.read) < 3600 { return known.script }
        let page = URL(string: "https://www.youtube.com/watch?v=\(videoID)")!
        let (html, _) = try await HTTP.data(HTTP.request(page, headers: ["User-Agent": Self.browserAgent]), "YouTube page")
        guard let served = String(decoding: html, as: UTF8.self).firstMatch("\"jsUrl\"\\s*:\\s*\"(/s/player/[^\"]+base\\.js)\"")?[1],
              let path = Self.solverVariant(of: served) else {
            throw YouTubeFailure(message: "The player script address was not found.")
        }
        if let known = solverScript, known.path == path {
            solverScript = (path, known.script, Date())
            return known.script
        }
        let (data, _) = try await HTTP.data(HTTP.request(URL(string: "https://www.youtube.com\(path)")!,
                                                         headers: ["User-Agent": Self.browserAgent]), "YouTube player script")
        let script = String(decoding: data, as: UTF8.self)
        solverScript = (path, script, Date())
        return script
    }

    private func mintVisitor() async -> String? {
        let body: JSONObject = ["context": ["client": ["clientName": "WEB", "clientVersion": YouTubeClient.web.version, "hl": "en", "gl": "US"]]]
        let request = HTTP.request(URL(static: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false"), method: "POST",
                                   headers: ["Content-Type": "application/json", "User-Agent": YouTubeClient.web.userAgent], body: jsonData(body))
        guard let (data, _) = try? await HTTP.data(request, "YouTube identity"), let json = try? parseJSONObject(data) else { return nil }
        return json.object("responseContext")?.string("visitorData")?.removingPercentEncoding
    }
}
