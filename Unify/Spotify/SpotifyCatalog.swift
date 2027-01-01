import Foundation

/// Spotify metadata over the Android client's spclient services (protocol/04 and 05 in the Android app):
/// Extended Metadata, the Playlist4 rootlist and playlists, Collection v2 and search.
/// No Web API scopes are involved. Spotify supplies metadata only; audio is the YouTube Music match.
/// The signed-in listener as Spotify shows them. Accounts made through Google, Facebook or Apple have
/// a generated username, so the display name is what the account page shows.
struct SpotifyProfile: Codable, Equatable {
    let username: String
    var displayName: String?
    var imageURL: URL?
}

/// What an artist's page shows, from Spotify: the artist, their monthly listeners, their most played
/// songs and their releases.
struct SpotifyArtistPage: Equatable {
    var artist: Music
    var monthlyListeners: Int?
    var popular: [Music] = []
    var popularReleases: [Music] = []
    var albums: [Music] = []
    var singles: [Music] = []
}

actor SpotifyCatalog {
    static let shared = SpotifyCatalog()

    private var cache: [String: Music] = [:]

    // MARK: Library

    /// The account's playlists, in the rootlist's order. Folder markers and deleted lists are dropped.
    func playlists() async throws -> [Music] {
        let username = try await SpotifySession.shared.requireUsername()
        var items = [Music]()
        var from = 0
        while true {
            let data = try await SpotifyHTTP.authenticated("playlist/v2/user/\(username)/rootlist", query: [
                ("decorate", "revision,attributes,length,owner,capabilities,status_code"),
                ("from", "\(from)"), ("length", "300"),
            ], operation: "Saved playlists")
            let page = try SpotifyDecoding.rootlistPage(data)
            items += page.items
            from += page.rawCount
            if !page.hasMore || page.rawCount == 0 { break }
        }
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    /// Saved tracks (Collection v2 set `collection`), newest first, hydrated up to [limit].
    func likedSongs(limit: Int = 1000) async throws -> TrackList {
        let username = try await SpotifySession.shared.requireUsername()
        let saved = try await collection(username: username, set: "collection").filter { $0.uri.hasPrefix("spotify:track:") }
        return try await trackList(Array(saved.prefix(limit)), newestFirst: true)
    }

    /// Every saved track, as URIs only: which songs show a filled heart.
    func likedTrackURIs() async throws -> Set<String> {
        let username = try await SpotifySession.shared.requireUsername()
        return Set(try await collection(username: username, set: "collection").map(\.uri).filter { $0.hasPrefix("spotify:track:") })
    }

    /// Saves a track to Liked Songs, or takes it out: one Collection v2 `WriteRequest` (protocol/05 in
    /// the Android app).
    func setLiked(_ trackURI: String, _ liked: Bool) async throws {
        let username = try await SpotifySession.shared.requireUsername()
        guard let uri = SpotifyIDs.canonical(trackURI), uri.hasPrefix("spotify:track:") else {
            throw SpotifyFailure(message: "Only Spotify songs can be liked on Spotify.")
        }
        _ = try await SpotifyHTTP.authenticated("collection/v2/write", operation: liked ? "Like" : "Unlike",
                                                body: SpotifyCollectionWrite.body(username: username, uri: uri, liked: liked, now: Date()),
                                                contentType: "application/vnd.collection-v2.spotify.proto")
    }

    private func collection(username: String, set: String) async throws -> [(uri: String, added: Date?)] {
        var found: [String: Int] = [:]
        var order = [String]()
        var token = ""
        var seen = Set<String>()
        while true {
            guard seen.insert(token).inserted else { throw SpotifyFailure(message: "Spotify library pagination is stuck.") }
            let body = proto {
                $0.string(1, username)
                $0.string(2, set)
                $0.string(3, token)
                $0.int(4, 300)
            }
            let data = try await SpotifyHTTP.authenticated("collection/v2/paging", operation: "Saved items", body: body,
                                                          contentType: "application/vnd.collection-v2.spotify.proto")
            let page = try Proto(data)
            for item in page.messages(1) {
                guard let uri = item.text(1).flatMap(SpotifyIDs.canonical) else { continue }
                if item.number(3) == 1 {
                    found[uri] = nil
                } else {
                    if found[uri] == nil { order.append(uri) }
                    found[uri] = item.number(2) ?? 0
                }
            }
            token = page.text(2) ?? ""
            if token.isEmpty { break }
        }
        return order.filter { found[$0] != nil }.sorted { (found[$0] ?? 0) > (found[$1] ?? 0) }
            .map { uri in (uri, found[uri].flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }) }
    }

    /// [entries] with their metadata, in order and with duplicates; unknown tracks are left out.
    private func trackList(_ entries: [(uri: String, added: Date?)], newestFirst: Bool = false) async throws -> TrackList {
        _ = try await hydrate(entries.map(\.uri))
        var list = TrackList(newestFirst: newestFirst)
        for entry in entries {
            guard let music = cache[entry.uri] else { continue }
            list.tracks.append(music)
            list.addedAt.append(entry.added)
        }
        return list
    }

    /// Every track of a playlist, in order and with duplicates, 100 rows per page.
    func playlistTracks(_ uri: String) async throws -> TrackList {
        guard let canonical = SpotifyIDs.canonical(uri), canonical.hasPrefix("spotify:playlist:") else {
            throw SpotifyFailure(message: "Invalid Spotify playlist.")
        }
        let id = canonical.split(separator: ":").last.map(String.init) ?? ""
        var entries = [(uri: String, added: Date?)]()
        var from = 0
        while true {
            let data = try await SpotifyHTTP.authenticated("playlist/v2/playlist/\(id)", query: [
                ("from", "\(from)"), ("length", "100"),
                ("decorate", "revision,attributes,length,owner,capabilities,status_code"),
            ], operation: "Spotify playlist")
            let page = try SpotifyDecoding.playlistPage(data)
            entries += zip(page.uris, page.added).map { (uri: $0, added: $1) }
            from += page.rawCount
            if !page.hasMore || page.rawCount == 0 || from >= 10_000 { break }
        }
        return try await trackList(entries)
    }

    /// The listener's display name and picture, from the profile service the Android client reads.
    func profile() async throws -> SpotifyProfile {
        let username = try await SpotifySession.shared.requireUsername()
        let data = try await SpotifyHTTP.authenticated("user-profile-view/v3/profile/\(username)", query: [
            ("playlist_limit", "0"), ("artist_limit", "0"),
        ], operation: "Spotify account profile", contentType: "application/json")
        return SpotifyDecoding.profile(try parseJSONObject(data), username: username)
    }

    /// The first tracks of a playlist, enough to build a cover from their albums when it has no picture.
    func playlistOpening(_ uri: String, count: Int = 12) async throws -> [Music] {
        guard let canonical = SpotifyIDs.canonical(uri), canonical.hasPrefix("spotify:playlist:") else {
            throw SpotifyFailure(message: "Invalid Spotify playlist.")
        }
        let id = canonical.split(separator: ":").last.map(String.init) ?? ""
        let data = try await SpotifyHTTP.authenticated("playlist/v2/playlist/\(id)", query: [
            ("from", "0"), ("length", "\(count)"), ("decorate", "revision,length"),
        ], operation: "Spotify playlist")
        return try await hydrate(SpotifyDecoding.playlistPage(data).uris)
    }

    // MARK: Playlist changes

    /// Adds [trackURIs] at the end of one of the account's own playlists, in order and with duplicates,
    /// as Playlist4 `ListChanges` on the playlist's current revision (protocol/05 and 06 in the Android
    /// app). A change based on a revision another client has moved past (409) is read and sent again.
    /// Spotify takes the change at once, but may still answer with the old list for a moment.
    func addTracks(_ trackURIs: [String], to playlistURI: String) async throws {
        let operation = "Add to playlist"
        let username = try await SpotifySession.shared.requireUsername()
        guard let canonical = SpotifyIDs.canonical(playlistURI), canonical.hasPrefix("spotify:playlist:") else {
            throw SpotifyFailure(message: "Invalid Spotify playlist.")
        }
        let id = canonical.split(separator: ":").last.map(String.init) ?? ""
        let uris = trackURIs.compactMap(SpotifyIDs.canonical).filter { $0.hasPrefix("spotify:track:") }
        guard !uris.isEmpty, uris.count == trackURIs.count else {
            throw SpotifyFailure(message: "A Spotify playlist only takes songs from Spotify.")
        }
        func send(_ chunk: [String]) async throws {
            let head = try Proto(try await SpotifyHTTP.authenticated("playlist/v2/playlist/\(id)", query: [
                ("from", "0"), ("length", "0"), ("decorate", "revision,length,owner"),
            ], operation: operation))
            guard head.text(16) == nil || head.text(16) == username else {
                throw SpotifyFailure(message: "Songs can only be added to your own Spotify playlists.", status: 403)
            }
            let now = Date()
            let changes = SpotifyPlaylistChanges.listChanges(revision: head.bytes(1), ops: [SpotifyPlaylistChanges.add(chunk, now: now)],
                                                             username: username, now: now)
            _ = try await SpotifyHTTP.authenticated("playlist/v2/playlist/\(id)/changes", operation: operation, body: changes)
        }
        for start in stride(from: 0, to: uris.count, by: SpotifyPlaylistChanges.addLimit) {
            let chunk = Array(uris[start..<min(start + SpotifyPlaylistChanges.addLimit, uris.count)])
            do {
                try await send(chunk)
            } catch let failure as SpotifyFailure where failure.status == 409 {
                try await send(chunk)
            }
        }
    }

    // MARK: Search

    func search(_ query: String) async throws -> [Music] {
        let data = try await SpotifyHTTP.authenticated("searchview/v3/search", query: [
            ("query", query), ("locale", Locale.current.identifier.replacingOccurrences(of: "_", with: "-")),
            ("entity_types", "album,artist,playlist,track"), ("limit", "20"), ("page_token", ""),
            ("album_states", "live,prerelease"), ("request_id", UUID().uuidString.lowercased()),
            ("timestamp", "\(Int(Date().timeIntervalSince1970 * 1000))"),
        ], operation: "Spotify search", contentType: "application/protobuf")
        return try SpotifyDecoding.search(data)
    }

    // MARK: Artists and albums

    /// The Spotify artist [name] stands for: the one credited under that name on [track] (a Spotify
    /// track, whose credits link each artist), or else the artist Spotify's search finds by that name,
    /// or by the first name of a credit such as "A, B". Nil when Spotify has no artist by the name.
    func artistURI(named name: String, onTrack track: String?) async throws -> String? {
        let wanted = SpotifyDecoding.nameKey(name)
        if let track = track.flatMap(SpotifyIDs.canonical), track.hasPrefix("spotify:track:"),
           let payload = try await Self.extensions([(track, 10)])[track], let entity = try? Proto(payload),
           let credit = SpotifyDecoding.trackArtists(entity).first(where: { SpotifyDecoding.nameKey($0.name) == wanted }) {
            return credit.uri
        }
        var names = [name]
        if let first = ListeningHistory.firstCredit(name), SpotifyDecoding.nameKey(first) != wanted { names.append(first) }
        for candidate in names {
            let key = SpotifyDecoding.nameKey(candidate)
            if let hit = try await search(candidate).first(where: { $0.kind == .artist && SpotifyDecoding.nameKey($0.title) == key }) {
                return hit.id
            }
        }
        return nil
    }

    /// An artist's page: their name and picture, their most played songs and their releases. The popular
    /// songs, popular releases and monthly listeners are extras the official page reads too; without
    /// them the page still has the artist's own top tracks and albums.
    func artistPage(_ uri: String) async throws -> SpotifyArtistPage {
        guard let artistURI = SpotifyIDs.canonical(uri), artistURI.hasPrefix("spotify:artist:") else {
            throw SpotifyFailure(message: "Invalid Spotify artist.")
        }
        async let metadata = Self.extensions([(artistURI, 8)])
        async let topPlayables = try? Self.extensions([(artistURI, 169)])
        async let releases = try? Self.extensions([(artistURI, 152)])
        async let listeners = try? Self.monthlyListeners(artistURI)
        guard let payload = try await metadata[artistURI], let entity = try? Proto(payload),
              let artist = SpotifyDecoding.artist(entity) else {
            throw SpotifyFailure(message: "Spotify has no page for this artist.")
        }
        let sections = SpotifyDecoding.artistSections(entity, region: Locale.current.region?.identifier)
        var popular = (await topPlayables)?[artistURI].flatMap { try? Proto($0) }.map(SpotifyDecoding.topPlayables) ?? []
        if popular.isEmpty { popular = sections.topTracks }
        let popularReleases = (await releases)?[artistURI].flatMap { try? Proto($0) }.map(SpotifyDecoding.popularReleases) ?? []

        let wanted = (popular: Array(popular.prefix(10)), releases: Array(popularReleases.prefix(12)),
                      albums: Array(sections.albums.prefix(50)), singles: Array(sections.singles.prefix(50)))
        let known = try await hydrate(wanted.popular + wanted.releases + wanted.albums + wanted.singles)
        let byURI = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func pick(_ uris: [String]) -> [Music] { uris.compactMap { byURI[$0] } }
        return SpotifyArtistPage(artist: artist, monthlyListeners: await listeners ?? nil, popular: pick(wanted.popular),
                                 popularReleases: pick(wanted.releases).map(SpotifyDecoding.release),
                                 albums: SpotifyDecoding.newestFirst(pick(wanted.albums)).map(SpotifyDecoding.release),
                                 singles: SpotifyDecoding.newestFirst(pick(wanted.singles)).map(SpotifyDecoding.release))
    }

    /// The songs of an album, disc by disc.
    func albumTracks(_ uri: String) async throws -> TrackList {
        guard let album = SpotifyIDs.canonical(uri), album.hasPrefix("spotify:album:") else {
            throw SpotifyFailure(message: "Invalid Spotify album.")
        }
        guard let payload = try await Self.extensions([(album, 9)])[album], let entity = try? Proto(payload) else {
            throw SpotifyFailure(message: "Spotify has no songs for this album.")
        }
        return TrackList(tracks: try await hydrate(SpotifyDecoding.albumTrackURIs(entity)))
    }

    /// The monthly listeners the artist's About shows (protocol/04: Extended Metadata's own count is not
    /// always the same).
    private static func monthlyListeners(_ uri: String) async throws -> Int? {
        let id = uri.split(separator: ":").last.map(String.init) ?? ""
        let data = try await SpotifyHTTP.authenticated("creatorabout/v0/artist/\(id)/about", query: [
            ("fields", "artist,listenerCount,monthlyListenerRank,isVerified"),
        ], operation: "Spotify artist", contentType: "application/json")
        return SpotifyDecoding.monthlyListeners(try parseJSONObject(data))
    }

    // MARK: Extended Metadata

    /// Tracks, albums and artists for [uris], in their order (duplicates kept); unknown ones are left out.
    func hydrate(_ uris: [String]) async throws -> [Music] {
        let valid = uris.compactMap(SpotifyIDs.canonical)
        var missing = [String]()
        var seen = Set<String>()
        for uri in valid where cache[uri] == nil && SpotifyIDs.metadataKind(uri) != nil && seen.insert(uri).inserted {
            missing.append(uri)
        }
        let chunks = stride(from: 0, to: missing.count, by: 40).map { Array(missing[$0..<min($0 + 40, missing.count)]) }
        // Four batches at a time, as the Android app does.
        var index = 0
        while index < chunks.count {
            let group = chunks[index..<min(index + 4, chunks.count)]
            let results = try await withThrowingTaskGroup(of: [String: Music].self) { tasks in
                for chunk in group { tasks.addTask { try await Self.fetchMetadata(chunk) } }
                var merged = [String: Music]()
                for try await result in tasks { merged.merge(result) { $1 } }
                return merged
            }
            cache.merge(results) { $1 }
            index += 4
        }
        return valid.compactMap { cache[$0] }
    }

    private static func fetchMetadata(_ uris: [String]) async throws -> [String: Music] {
        var result = [String: Music]()
        for (uri, payload) in try await extensions(uris.compactMap { uri in SpotifyIDs.metadataKind(uri).map { (uri, $0) } }) {
            guard let entity = try? Proto(payload) else { continue }
            let music: Music? = switch SpotifyIDs.metadataKind(uri) {
            case 8: SpotifyDecoding.artist(entity)
            case 9: SpotifyDecoding.album(entity)
            case 10: SpotifyDecoding.track(entity)
            default: nil
            }
            if let music { result[uri] = music }
        }
        return result
    }

    /// The payload of each requested extension kind, by entity URI. One kind per URI in a request:
    /// the answer is keyed by URI alone.
    private static func extensions(_ requests: [(uri: String, kind: Int)]) async throws -> [String: Data] {
        let body = proto { request in
            for (uri, kind) in requests {
                request.message(2) { entity in
                    entity.string(1, uri)
                    entity.message(2) { $0.int(1, kind) }
                }
            }
        }
        let data = try await SpotifyHTTP.authenticated("extended-metadata/v0/extended-metadata",
                                                      operation: "Spotify metadata", body: body)
        return try SpotifyDecoding.metadataExtensions(data)
    }
}

/// Decoders for the spclient messages, kept free of I/O so tests can feed them built messages.
/// Collection v2 `WriteRequest`: 1 username, 2 set, 3 items. `CollectionItem`: 1 uri, 2 added_at
/// (seconds), 3 is_removed.
enum SpotifyCollectionWrite {
    static func body(username: String, uri: String, liked: Bool, now: Date) -> Data {
        proto { request in
            request.string(1, username)
            request.string(2, "collection")
            request.message(3) { item in
                item.string(1, uri)
                item.int(2, Int64(now.timeIntervalSince1970))
                if !liked { item.bool(3, true) }
            }
        }
    }
}

/// Playlist4 changes (`playlist4_external.proto`), as the Android client posts them to
/// `playlist/v2/playlist/{id}/changes`. `ListChanges`: 1 base_revision, 2 deltas. `Delta`: 1 base_version,
/// 2 ops, 4 info (`ChangeInfo`: 1 user, 2 timestamp). `Op`: 1 kind (2 = add), 2 add. `Add`: 2 items,
/// 4 add_last, 5 add_first. `Item`: 1 uri, 2 attributes (`ItemAttributes`: 2 timestamp).
enum SpotifyPlaylistChanges {
    /// Tracks sent in one change.
    static let addLimit = 100
    static let addKind = 2

    static func listChanges(revision: Data?, ops: [Data], username: String, now: Date) -> Data {
        proto { changes in
            if let revision { changes.bytes(1, revision) }
            changes.message(2) { delta in
                if let revision { delta.bytes(1, revision) }
                for op in ops { delta.bytes(2, op) }
                delta.message(4) { info in
                    info.string(1, username)
                    info.int(2, milliseconds(now))
                }
            }
        }
    }

    /// Appends [uris] in their order, duplicates and all.
    static func add(_ uris: [String], now: Date) -> Data {
        proto { op in
            op.int(1, addKind)
            op.message(2) { add in
                for uri in uris {
                    add.message(2) { item in
                        item.string(1, uri)
                        item.message(2) { $0.int(2, milliseconds(now)) }
                    }
                }
                add.bool(4, true)
            }
        }
    }

    private static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}

enum SpotifyDecoding {
    struct Page {
        var items: [Music] = []
        var uris: [String] = []
        /// When each of [uris] was added (`ItemAttributes.timestamp`), nil when the answer does not say.
        var added: [Date?] = []
        var rawCount: Int
        var hasMore: Bool
    }

    static func rootlistPage(_ data: Data) throws -> Page {
        let response = try Proto(data)
        let contents = response.message(5)
        let items = contents?.messages(3) ?? []
        let metadata = contents?.messages(4) ?? []
        var music = [Music]()
        for (index, item) in items.enumerated() {
            guard let uri = item.text(1).flatMap(SpotifyIDs.canonical), uri.hasPrefix("spotify:playlist:") else { continue }
            let info = index < metadata.count ? metadata[index] : nil
            let status = info?.signed(9) ?? 0
            if (400...599).contains(status) { continue }
            let attributes = info?.message(2)
            let title = attributes?.text(1).flatMap { $0.isEmpty ? nil : $0 } ?? "Playlist"
            music.append(Music(
                id: uri, title: title, subtitle: info?.number(3).map(formatSongCount) ?? "Playlist", kind: .playlist,
                imageURL: playlistImage(attributes), note: attributes?.text(2) ?? "", owner: info?.text(5)
            ))
        }
        let from = contents?.number(1) ?? 0
        let total = response.number(2) ?? items.count
        return Page(items: music, rawCount: items.count, hasMore: contents?.number(2) == 1 || from + items.count < total)
    }

    static func playlistPage(_ data: Data) throws -> Page {
        let list = try Proto(data)
        let contents = list.message(5)
        let raw = contents?.messages(3) ?? []
        let tracks = raw.compactMap { item -> (String, Date?)? in
            guard let uri = item.text(1).flatMap(SpotifyIDs.canonical), uri.hasPrefix("spotify:track:") else { return nil }
            let milliseconds = item.message(2)?.number(2) ?? 0
            return (uri, milliseconds > 0 ? Date(timeIntervalSince1970: Double(milliseconds) / 1000) : nil)
        }
        let total = list.number(2) ?? raw.count
        return Page(uris: tracks.map(\.0), added: tracks.map(\.1), rawCount: raw.count,
                    hasMore: contents?.number(2) == 1 || (contents?.number(1) ?? 0) + raw.count < total)
    }

    /// The profile answer; field names differ between versions, so each known spelling is tried.
    static func profile(_ response: JSONObject, username: String) -> SpotifyProfile {
        let json = response.object("profile") ?? response
        let name = ["display_name", "displayName", "name"].lazy
            .compactMap { json.string($0)?.trimmed }.first { !$0.isEmpty }
        func image(_ value: Any?) -> URL? {
            if let text = value as? String { return SpotifyIDs.artwork(text) }
            if let object = value as? JSONObject {
                return ["url", "uri", "image_url"].lazy.compactMap { SpotifyIDs.artwork(object.string($0)) }.first
            }
            return nil
        }
        let picture = ["image_url", "imageUrl", "avatar_url", "picture"].lazy.compactMap { image(json[$0]) }.first
            ?? ((json["images"] as? [Any]) ?? []).lazy.compactMap(image).first
        return SpotifyProfile(username: username, displayName: name, imageURL: picture)
    }

    static func playlistImage(_ attributes: Proto?) -> URL? {
        guard let attributes else { return nil }
        if let sized = attributes.messages(13).lazy.compactMap({ SpotifyIDs.artwork($0.text(2)) }).first { return sized }
        guard let picture = attributes.bytes(3) else { return nil }
        if picture.count == 20 { return SpotifyIDs.image(fileID: picture) }
        return SpotifyIDs.artwork(String(data: picture, encoding: .utf8))
    }

    /// Payloads by entity URI, for entities answered with status 0 or 200.
    static func metadataExtensions(_ data: Data) throws -> [String: Data] {
        var result = [String: Data]()
        for array in try Proto(data).messages(2) {
            let provider = array.message(1)?.number(1) ?? 0
            if provider != 0 && provider != 200 { continue }
            for entity in array.messages(3) {
                let status = entity.message(1)?.number(1) ?? 0
                if status != 0 && status != 200 { continue }
                guard let uri = entity.text(2).flatMap(SpotifyIDs.canonical), let payload = entity.message(3)?.bytes(2) else { continue }
                result[uri] = payload
            }
        }
        return result
    }

    static func track(_ track: Proto) -> Music? {
        guard let uri = SpotifyIDs.uri(kind: "track", gid: track.bytes(1)), let title = track.text(2), !title.isEmpty else { return nil }
        let album = track.message(3).flatMap(self.album)
        let artists = track.messages(4).compactMap { $0.text(2) }.filter { !$0.isEmpty }
        return Music(id: uri, title: title, subtitle: artists.isEmpty ? album?.subtitle ?? "" : artists.joined(separator: ", "),
                     kind: .track, imageURL: album?.imageURL, durationMs: max(0, track.signed(7) ?? 0), album: album?.title ?? "")
    }

    static func album(_ album: Proto) -> Music? {
        guard let uri = SpotifyIDs.uri(kind: "album", gid: album.bytes(1)), let title = album.text(2), !title.isEmpty else { return nil }
        let artists = album.messages(3).compactMap { $0.text(2) }.joined(separator: ", ")
        let images = (album.message(17)?.messages(1) ?? []) + album.messages(9)
        let year = album.message(6)?.signed(1) ?? 0
        return Music(id: uri, title: title, subtitle: artists, kind: .album, imageURL: largestImage(images), note: year > 0 ? "\(year)" : "")
    }

    static func artist(_ artist: Proto) -> Music? {
        guard let uri = SpotifyIDs.uri(kind: "artist", gid: artist.bytes(1)), let title = artist.text(2), !title.isEmpty else { return nil }
        let images = artist.messages(17).flatMap { $0.messages(1) } + artist.messages(11)
        return Music(id: uri, title: title, subtitle: "Artist", kind: .artist, imageURL: largestImage(images))
    }

    /// The artists a `metadata.Track` credits (4 `artist[]`: 1 gid, 2 name), with their URIs.
    static func trackArtists(_ track: Proto) -> [(uri: String, name: String)] {
        track.messages(4).compactMap { artist in
            guard let uri = SpotifyIDs.uri(kind: "artist", gid: artist.bytes(1)), let name = artist.text(2), !name.isEmpty else { return nil }
            return (uri, name)
        }
    }

    /// What `metadata.Artist` lists for the page: 4 `top_track[]` by country (1 country, 2 `track[]`),
    /// 5 albums and 6 singles (each group 1 = `album[]`). Tracks and albums carry only their gid here.
    struct ArtistSections: Equatable {
        var topTracks: [String] = []
        var albums: [String] = []
        var singles: [String] = []
    }

    /// [region]'s top tracks where Spotify lists them, otherwise the first list it gives.
    static func artistSections(_ artist: Proto, region: String?) -> ArtistSections {
        func uris(_ items: [Proto], kind: String) -> [String] { items.compactMap { SpotifyIDs.uri(kind: kind, gid: $0.bytes(1)) } }
        let countries = artist.messages(4)
        let top = countries.first { $0.text(1) != nil && $0.text(1)?.uppercased() == region?.uppercased() }
            ?? countries.first { !$0.messages(2).isEmpty }
        return ArtistSections(topTracks: uris(top?.messages(2) ?? [], kind: "track"),
                              albums: uris(artist.messages(5).flatMap { $0.messages(1) }, kind: "album"),
                              singles: uris(artist.messages(6).flatMap { $0.messages(1) }, kind: "album"))
    }

    /// `TopPlayables` (extension 169): 1 → 1 `track[]`, each 1 = a track URI.
    static func topPlayables(_ payload: Proto) -> [String] {
        (payload.message(1)?.messages(1) ?? []).compactMap { $0.text(1).flatMap(SpotifyIDs.canonical) }
            .filter { $0.hasPrefix("spotify:track:") }
    }

    /// `PopularReleases` (extension 152): 1 `release[]`, each 1 = an album URI.
    static func popularReleases(_ payload: Proto) -> [String] {
        payload.messages(1).compactMap { $0.text(1).flatMap(SpotifyIDs.canonical) }.filter { $0.hasPrefix("spotify:album:") }
    }

    /// The tracks of a `metadata.Album`: 11 `disc[]`, each 3 `track[]` with 1 = gid.
    static func albumTrackURIs(_ album: Proto) -> [String] {
        album.messages(11).flatMap { $0.messages(3) }.compactMap { SpotifyIDs.uri(kind: "track", gid: $0.bytes(1)) }
    }

    /// The `monthlyListeners` of `creatorabout`; nil without one.
    static func monthlyListeners(_ about: JSONObject) -> Int? {
        about.int("monthlyListeners").flatMap { $0 > 0 ? $0 : nil }
    }

    /// Releases on an artist's page say when they came out rather than who made them.
    static func release(_ album: Music) -> Music {
        var release = album
        if !album.note.isEmpty { release.subtitle = album.note }
        return release
    }

    /// Albums by year, newest first; those of one year, and those without one (last), keep their order.
    static func newestFirst(_ albums: [Music]) -> [Music] {
        albums.enumerated().sorted { a, b in
            let x = Int(a.element.note) ?? 0, y = Int(b.element.note) ?? 0
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }

    /// Names as compared when looking for an artist: without case, accents or spaces around.
    static func nameKey(_ name: String) -> String {
        name.trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func largestImage(_ images: [Proto]) -> URL? {
        images.sorted { ($0.signed(3) ?? 0) > ($1.signed(3) ?? 0) }.lazy.compactMap { SpotifyIDs.image(fileID: $0.bytes(1)) }.first
    }

    /// `MainViewResponse.hits`: tracks, albums, artists and playlists; video entries are left out.
    static func search(_ data: Data) throws -> [Music] {
        var seen = Set<String>()
        return try Proto(data).messages(1).compactMap { entity -> Music? in
            guard let uri = entity.text(1), let title = entity.text(2), !title.isEmpty else { return nil }
            let kind: MusicKind
            if uri.hasPrefix("spotify:artist:") { kind = .artist }
            else if uri.hasPrefix("spotify:track:") { kind = .track }
            else if uri.hasPrefix("spotify:album:") { kind = .album }
            else if uri.hasPrefix("spotify:playlist:") { kind = .playlist }
            else { return nil }
            let track = kind == .track ? entity.message(5) : nil
            if let type = track?.number(14), (3...4).contains(type) { return nil }
            let subtitle: String = switch kind {
            case .track: track?.messages(4).compactMap { $0.text(2) }.joined(separator: ", ") ?? ""
            case .album: entity.message(6)?.texts(1).joined(separator: ", ") ?? ""
            case .playlist: entity.message(7)?.number(3).map { formatSongCount(Int($0)) } ?? ""
            case .artist: "Artist"
            }
            guard seen.insert(uri).inserted else { return nil }
            let seconds = min(max(track?.message(18)?.number(1) ?? 0, 0), 2_000_000)
            // The answer does not name a playlist's owner; its page counts the songs itself.
            return Music(id: uri, title: title, subtitle: subtitle, kind: kind, imageURL: SpotifyIDs.artwork(entity.text(3)),
                         durationMs: seconds * 1000, owner: kind == .playlist ? "" : nil)
        }
    }
}
