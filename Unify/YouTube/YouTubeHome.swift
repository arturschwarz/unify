import Foundation

/// A titled row of YouTube Music's Home or New releases page.
struct HomeShelf: Equatable, Identifiable {
    let title: String
    var items: [Music]
    var id: String { title.lowercased() }
}

/// YouTube Music's Home and New releases pages (the Android app's `YouTubePages.homePage`).
extension YouTubeParsing {
    /// The page's rows of songs, albums, playlists and artists, in order. Podcasts are left out, as
    /// are rows with nothing to show (the moods and genres buttons).
    static func shelves(_ response: JSONObject) -> [HomeShelf] {
        let sections = firstInJSON(response) { $0.object("sectionListRenderer") ?? $0.object("sectionListContinuation") }
        let shelves = (sections?.objects("contents") ?? []).compactMap { section -> HomeShelf? in
            if let carousel = section.object("musicCarouselShelfRenderer") {
                let header = carousel.object("header")?.object("musicCarouselShelfBasicHeaderRenderer")
                return shelf(runsText(header?.object("title")), carousel.objects("contents"))
            }
            if let plain = section.object("musicShelfRenderer") {
                return shelf(runsText(plain.object("title")), plain.objects("contents"))
            }
            return nil
        }
        return merged(shelves)
    }

    /// Shelves of the same title (a later page repeats some) become one, in the first one's place.
    static func merged(_ shelves: [HomeShelf]) -> [HomeShelf] {
        var order = [String]()
        var byID = [String: HomeShelf]()
        for shelf in shelves {
            if byID[shelf.id] == nil {
                order.append(shelf.id)
                byID[shelf.id] = shelf
            } else {
                byID[shelf.id]?.items += shelf.items
            }
        }
        return order.compactMap { id in
            guard var shelf = byID[id] else { return nil }
            var seen = Set<String>()
            shelf.items = shelf.items.filter { seen.insert($0.id).inserted }
            return shelf
        }
    }

    /// The token of the Home page's next rows.
    static func sectionContinuation(_ response: JSONObject) -> String? {
        firstInJSON(response) { $0.object("nextContinuationData")?.string("continuation") }
    }

    private static func shelf(_ title: String?, _ rows: [JSONObject]) -> HomeShelf? {
        guard let title else { return nil }
        let items = rows.compactMap { row -> Music? in
            if let renderer = row.object("musicTwoRowItemRenderer") { return card(renderer) }
            if let renderer = row.object("musicResponsiveListItemRenderer"), !isPodcast(renderer) { return trackRow(renderer) }
            return nil
        }
        return items.isEmpty ? nil : HomeShelf(title: title, items: items)
    }

    /// A two-row card: a song or video (it carries a watch endpoint), or a page to open.
    private static func card(_ renderer: JSONObject) -> Music? {
        guard !isPodcast(renderer),
              let titleRun = renderer.object("title")?.objects("runs").first, let title = titleRun.string("text") else { return nil }
        let endpoint = renderer.object("navigationEndpoint") ?? titleRun.object("navigationEndpoint")
        let subtitle = runsText(renderer.object("subtitle")) ?? ""
        let thumbnail = renderer.object("thumbnailRenderer")?.object("musicThumbnailRenderer")?.object("thumbnail")?
            .objects("thumbnails").last?.string("url")
        if let videoID = endpoint?.object("watchEndpoint")?.string("videoId") {
            // "Artist • 4.1M views": only the artist names the song.
            let artist = subtitle.components(separatedBy: " • ").first { $0 != "Song" && $0 != "Video" } ?? ""
            return Music(id: YouTubeIDs.track + videoID, title: title, subtitle: artist, kind: .track,
                         imageURL: largestImage(thumbnail, videoID: videoID))
        }
        guard let browse = endpoint?.object("browseEndpoint"), let browseID = browse.string("browseId") else { return nil }
        let page = browse.object("browseEndpointContextSupportedConfigs")?.object("browseEndpointContextMusicConfig")?.string("pageType")
        let image = thumbnail.flatMap { largestImage($0, videoID: "") }
        if page == "MUSIC_PAGE_TYPE_ALBUM" {
            // An album plays as the playlist its play button names.
            guard let playlist = firstInJSON(renderer.object("thumbnailOverlay"), {
                $0.object("watchPlaylistEndpoint")?.string("playlistId") ?? $0.object("watchEndpoint")?.string("playlistId")
            }) else { return nil }
            return Music(id: YouTubeIDs.playlist + playlist, title: title, subtitle: subtitle, kind: .album, imageURL: image)
        }
        if page == "MUSIC_PAGE_TYPE_ARTIST" {
            return Music(id: YouTubeIDs.artist + browseID, title: title, subtitle: "Artist", kind: .artist, imageURL: image)
        }
        guard browseID.hasPrefix("VL"), !browseID.hasPrefix("VLSE") else { return nil }
        return Music(id: YouTubeIDs.playlist + browseID.dropFirst(2), title: title, subtitle: subtitle, kind: .playlist, imageURL: image)
    }

    private static func isPodcast(_ renderer: JSONObject) -> Bool {
        firstInJSON(renderer) { node -> Bool? in
            let kind = node.object("watchEndpointMusicConfig")?.string("musicVideoType")
                ?? node.object("browseEndpointContextMusicConfig")?.string("pageType") ?? ""
            return kind.contains("PODCAST") || kind.contains("EPISODE") || kind.contains("NON_MUSIC") ? true : nil
        } == true
    }

    /// Whether [videoID] has a picture of its own, from its row in a YouTube Music `next` answer; nil
    /// when the answer has no such row. A "song" (`MUSIC_VIDEO_TYPE_ATV`) is an art track: its picture
    /// is only the cover, which Unify shows itself.
    static func hasMusicVideo(_ response: JSONObject, videoID: String) -> Bool? {
        guard let row = firstInJSON(response, { node -> JSONObject? in
            let row = node.object("playlistPanelVideoRenderer")
            return row?.string("videoId") == videoID ? row : nil
        }) else { return nil }
        let type = firstInJSON(row) { $0.object("watchEndpointMusicConfig")?.string("musicVideoType") }
        return type != "MUSIC_VIDEO_TYPE_ATV"
    }
}

extension YouTubeMusic {
    /// YouTube Music's suggestions as it shows them to anyone.
    func homeShelves() async throws -> [HomeShelf] {
        try await Self.homePages { body, query in try await self.musicRequest("browse", body, query: query) }
    }

    /// New albums, singles and music videos.
    func newReleaseShelves() async throws -> [HomeShelf] {
        YouTubeParsing.shelves(try await musicRequest("browse", ["browseId": "FEmusic_new_releases"]))
    }

    /// Whether [videoID] has a music video to show. Asked of `next` (the up-next list), which answers
    /// anonymously; the `player` endpoint puts YouTube's bot check on this question too. No answer
    /// is an error, not a "no", and is asked again next time.
    func hasMusicVideo(_ videoID: String) async throws -> Bool {
        if let known = musicVideos[videoID] { return known }
        if let running = musicVideoChecks[videoID] { return try await running.value }
        let check = Task {
            let response = try await musicRequest("next", ["videoId": videoID])
            guard let found = YouTubeParsing.hasMusicVideo(response, videoID: videoID) else {
                throw YouTubeFailure(message: "YouTube Music did not describe this video.")
            }
            return found
        }
        musicVideoChecks[videoID] = check
        defer { musicVideoChecks[videoID] = nil }
        let found = try await check.value
        musicVideos[videoID] = found
        return found
    }

    /// The Home page and its next rows; [browse] sends a browse request with its body and query.
    static func homePages(_ browse: (JSONObject, [(String, String)]) async throws -> JSONObject) async throws -> [HomeShelf] {
        let first = try await browse(["browseId": "FEmusic_home"], [])
        var shelves = YouTubeParsing.shelves(first)
        if let token = YouTubeParsing.sectionContinuation(first),
           let next = try? await browse([:], [("ctoken", token), ("continuation", token), ("type", "next")]) {
            shelves += YouTubeParsing.shelves(next)
        }
        return YouTubeParsing.merged(shelves)
    }
}

extension YouTubeAccount {
    /// The suggestions YouTube Music makes for the signed-in listener.
    func homeShelves() async throws -> [HomeShelf] {
        try await YouTubeMusic.homePages { body, query in try await self.request("browse", body, query: query) }
    }
}

/// An artist's page on YouTube Music: their albums, singles and EPs, and the artists it relates.
struct ArtistPage: Equatable {
    var releases: [Music] = []
    var related: [Music] = []
}

extension YouTubeParsing {
    struct ArtistLink: Equatable {
        let name: String
        let browseID: String
    }

    /// Every artist a response credits with a link to their page, each once, in order.
    static func artistLinks(_ response: Any) -> [ArtistLink] {
        var links = [ArtistLink]()
        var seen = Set<String>()
        walkJSON(response) { node in
            guard let name = node.string("text"),
                  let browse = node.object("navigationEndpoint")?.object("browseEndpoint"),
                  let id = browse.string("browseId"),
                  browse.object("browseEndpointContextSupportedConfigs")?.object("browseEndpointContextMusicConfig")?
                    .string("pageType") == "MUSIC_PAGE_TYPE_ARTIST",
                  seen.insert(id).inserted else { return }
            links.append(ArtistLink(name: name, browseID: id))
        }
        return links
    }

    /// The releases and related artists of an artist's page. Releases name [artist], since the page
    /// leaves the artist out of their lines; what the artist only appears on is left out.
    static func artistPage(_ response: JSONObject, artist: String) -> ArtistPage {
        var page = ArtistPage()
        var seen = Set<String>()
        for shelf in shelves(response) {
            let title = shelf.title.lowercased()
            if title.contains("featured") || title.contains("appears") { continue }
            for item in shelf.items where seen.insert(item.id).inserted {
                switch item.kind {
                case .album:
                    var release = item
                    release.subtitle = [artist, item.subtitle].filter { !$0.isEmpty }.joined(separator: " • ")
                    page.releases.append(release)
                case .artist:
                    page.related.append(item)
                case .track, .playlist:
                    break
                }
            }
        }
        return page
    }

    /// The year a release line names ("Single • 2025"), if any.
    static func releaseYear(_ subtitle: String) -> Int? {
        subtitle.components(separatedBy: " • ").reversed().compactMap { part -> Int? in
            let text = part.trimmed
            guard text.count == 4, let year = Int(text), (1900...2100).contains(year) else { return nil }
            return year
        }.first
    }
}

extension YouTubeMusic {
    func artistPage(_ browseID: String, artist: String) async throws -> ArtistPage {
        YouTubeParsing.artistPage(try await musicRequest("browse", ["browseId": browseID]), artist: artist)
    }
}
