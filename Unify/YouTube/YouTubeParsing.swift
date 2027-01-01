import Foundation

/// One format of a video, as the player endpoint describes it.
struct YouTubeFormat: Equatable {
    var itag: Int
    var url: String?
    var signatureCipher: String?
    var mimeType: String
    var bitrate: Int
    var contentLength: Int64
    /// The picture's height; 0 for audio.
    var height: Int = 0
}

/// Parsers for InnerTube answers (music.youtube.com's WEB_REMIX client and the player endpoint).
enum YouTubeParsing {
    private static let durationPattern = "\\d{1,2}(:\\d{2}){1,2}"
    private static let typeLabels: Set<String> = ["Song", "Video", "Episode"]
    private static let albumPage = "MUSIC_PAGE_TYPE_ALBUM"
    /// "233M plays", "15M views": a row's audience, never its artist.
    private static let countPattern = "[\\d.,]+[KMB]? (?:plays|views)"

    /// Every track row of a search, browse or continuation answer.
    static func trackRows(_ response: Any) -> [Music] {
        var rows = [Music]()
        walkJSON(response) { node in
            if let renderer = node.object("musicResponsiveListItemRenderer"), let track = trackRow(renderer) { rows.append(track) }
        }
        return rows
    }

    /// Every playlist among a search answer's rows.
    static func playlistRows(_ response: Any) -> [Music] {
        var rows = [Music]()
        var seen = Set<String>()
        walkJSON(response) { node in
            guard let renderer = node.object("musicResponsiveListItemRenderer"),
                  let browseID = renderer.object("navigationEndpoint")?.object("browseEndpoint")?.string("browseId"),
                  browseID.hasPrefix("VL"), !browseID.hasPrefix("VLSE"), seen.insert(browseID).inserted else { return }
            let columns = renderer.objects("flexColumns").map { runs($0).compactMap { $0["text"] as? String }.joined().trimmed }
            guard let title = columns.first, !title.isEmpty else { return }
            let image = renderer.object("thumbnail")?.object("musicThumbnailRenderer")?.object("thumbnail")?.objects("thumbnails").last?.string("url")
            rows.append(Music(id: YouTubeIDs.playlist + browseID.dropFirst(2), title: title, subtitle: columns.dropFirst().first ?? "",
                              kind: .playlist, imageURL: image.flatMap { largestImage($0, videoID: "") }))
        }
        return rows
    }

    private static func runs(_ column: JSONObject?) -> [JSONObject] {
        column?.object("musicResponsiveListItemFlexColumnRenderer")?.object("text")?.objects("runs") ?? []
    }

    static func trackRow(_ renderer: JSONObject) -> Music? {
        let flex = renderer.objects("flexColumns")
        guard let titleRun = runs(flex.first).first, let title = titleRun.string("text") else { return nil }
        guard let videoID = titleRun.object("navigationEndpoint")?.object("watchEndpoint")?.string("videoId")
            ?? renderer.object("playlistItemData")?.string("videoId") else { return nil }
        // Groups of runs separated by bullets: [type label], artists, album or views, duration.
        var groups = [[JSONObject]]()
        for column in flex.dropFirst() {
            var current = [JSONObject]()
            for run in runs(column) {
                if run["text"] as? String == " • " {
                    if !current.isEmpty { groups.append(current) }
                    current = []
                } else {
                    current.append(run)
                }
            }
            if !current.isEmpty { groups.append(current) }
        }
        let texts = groups.map { $0.compactMap { $0["text"] as? String }.joined().trimmed }
        let fixed = renderer.objects("fixedColumns").first?.object("musicResponsiveListItemFixedColumnRenderer")?
            .object("text")?.objects("runs").first?.string("text")
        let duration = texts.last { $0.matches(durationPattern) } ?? fixed.flatMap { $0.matches(durationPattern) ? $0 : nil }
        let albumIndex = groups.firstIndex { group in group.contains { pageType($0) == albumPage } }
        let rest = texts.enumerated().filter { index, text in
            !text.isEmpty && !text.matches(durationPattern) && index != albumIndex &&
                !(index == 0 && typeLabels.contains(text)) && !text.matches(countPattern)
        }
        let thumbnails = renderer.object("thumbnail")?.object("musicThumbnailRenderer")?.object("thumbnail")?.objects("thumbnails")
        return Music(
            id: YouTubeIDs.track + videoID, title: title, subtitle: rest.first?.element ?? "", kind: .track,
            imageURL: largestImage(thumbnails?.last?.string("url"), videoID: videoID),
            durationMs: duration.map(durationMs) ?? 0, album: albumIndex.map { texts[$0] } ?? ""
        )
    }

    private static func pageType(_ run: JSONObject) -> String? {
        run.object("navigationEndpoint")?.object("browseEndpoint")?.object("browseEndpointContextSupportedConfigs")?
            .object("browseEndpointContextMusicConfig")?.string("pageType")
    }

    static func durationMs(_ text: String) -> Int {
        text.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } * 1000
    }

    /// Album art is served at any size: ask for a large square. Video stills fall back to their HD frame.
    static func largestImage(_ url: String?, videoID: String) -> URL? {
        guard let url else { return videoID.isEmpty ? nil : URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg") }
        if url.contains("googleusercontent.com") || url.contains("ggpht.com") {
            return URL(string: url.replacing(pattern: "=w\\d+-h\\d+.*$", with: "=w544-h544-l90-rj"))
        }
        return URL(string: url)
    }

    /// The next page token; [preferShelf] reads it from the track shelf rather than from suggestions.
    static func continuation(_ response: JSONObject, preferShelf: Bool) -> String? {
        let root: Any = preferShelf ? (firstInJSON(response) { $0.object("musicPlaylistShelfRenderer") } ?? response) : response
        return firstInJSON(root) { $0.object("continuationCommand")?.string("token") }
            ?? firstInJSON(root) { $0.object("nextContinuationData")?.string("continuation") }
    }

    static func playlistTitle(_ response: JSONObject) -> String? {
        firstInJSON(response) { node -> String? in
            let header = node.object("musicResponsiveHeaderRenderer") ?? node.object("musicDetailHeaderRenderer")
                ?? node.object("musicEditablePlaylistDetailHeaderRenderer")?.object("header")?.object("musicResponsiveHeaderRenderer")
            return header?.object("title")?.objects("runs").first?.string("text")
        }
    }

    static func playlistImage(_ response: JSONObject) -> URL? {
        let url = firstInJSON(response) { node -> String? in
            node.object("musicResponsiveHeaderRenderer")?.object("thumbnail")?.object("musicThumbnailRenderer")?
                .object("thumbnail")?.objects("thumbnails").last?.string("url")
        }
        return url.flatMap { largestImage($0, videoID: "") }
    }

    /// Audio-only formats AVFoundation decodes: AAC in MP4. Opus in WebM is left out.
    static func audioFormats(_ response: JSONObject) -> [YouTubeFormat] {
        guard let data = response.object("streamingData") else { return [] }
        return (data.objects("adaptiveFormats") + data.objects("formats")).compactMap { format in
            guard let mime = format.string("mimeType"), mime.hasPrefix("audio/mp4") else { return nil }
            return YouTubeFormat(
                itag: format.int("itag") ?? 0, url: format.string("url"),
                signatureCipher: format.string("signatureCipher") ?? format.string("cipher"),
                mimeType: mime, bitrate: format.int("bitrate") ?? 0, contentLength: format.int64("contentLength") ?? -1
            )
        }
    }

    /// Picture-only formats AVFoundation decodes: H.264 in MP4. VP9 and AV1 copies are left out.
    static func videoFormats(_ response: JSONObject) -> [YouTubeFormat] {
        guard let data = response.object("streamingData") else { return [] }
        return data.objects("adaptiveFormats").compactMap { format in
            guard let mime = format.string("mimeType"), mime.hasPrefix("video/mp4"), mime.contains("avc1"),
                  let height = format.int("height"), height > 0 else { return nil }
            return YouTubeFormat(
                itag: format.int("itag") ?? 0, url: format.string("url"),
                signatureCipher: format.string("signatureCipher") ?? format.string("cipher"),
                mimeType: mime, bitrate: format.int("bitrate") ?? 0, contentLength: format.int64("contentLength") ?? -1,
                height: height
            )
        }
    }

    /// The tallest picture at or under [maxHeight] first; past that, the smallest one over it.
    static func preferredVideo(_ formats: [YouTubeFormat], maxHeight: Int) -> [YouTubeFormat] {
        let fitting = formats.filter { $0.height <= maxHeight }
            .sorted { ($0.height, $0.bitrate) > ($1.height, $1.bitrate) }
        let larger = formats.filter { $0.height > maxHeight }
            .sorted { ($0.height, $1.bitrate) < ($1.height, $0.bitrate) }
        return fitting + larger
    }

    /// Highest bitrate first; formats with a known length first, since the player can then seek in them.
    static func preferredOrder(_ formats: [YouTubeFormat]) -> [YouTubeFormat] {
        formats.sorted {
            if ($0.contentLength > 0) != ($1.contentLength > 0) { return $0.contentLength > 0 }
            return $0.bitrate > $1.bitrate
        }
    }

    private static func matchingKey(_ text: String) -> String {
        text.lowercased().replacing(pattern: "[(\\[][^)\\]]*[)\\]]", with: " ")
            .replacing(pattern: "[^\\p{L}\\p{N}]+", with: " ").trimmed
    }

    /// Official uploads that exist only as videos are kept when their channel is an artist the songs
    /// shelf already shows; covers and lyric videos come from channels it does not show.
    static func mergeVideoUploads(songs: [Music], videos: [Music]) -> [Music] {
        guard !videos.isEmpty else { return songs }
        let artists = Set(songs.map { matchingKey($0.subtitle) })
        let ids = Set(songs.map(\.id))
        var keys = Set(songs.map { "\(matchingKey($0.title))|\(matchingKey($0.subtitle))" })
        var kept = [Int: Music]()
        for (rank, video) in videos.enumerated() {
            let known = songs.isEmpty || artists.contains(matchingKey(video.subtitle))
            if known, !ids.contains(video.id), keys.insert("\(matchingKey(video.title))|\(matchingKey(video.subtitle))").inserted {
                kept[rank] = video
            }
        }
        guard !kept.isEmpty else { return songs }
        var merged = [Music]()
        for rank in 0..<max(songs.count, videos.count) {
            if rank < songs.count { merged.append(songs[rank]) }
            if let video = kept[rank] { merged.append(video) }
        }
        return merged
    }

    // MARK: Signed-in pages

    static func accountMenu(_ response: JSONObject) -> YouTubeAccountInfo? {
        guard let header = firstInJSON(response, { $0.object("activeAccountHeaderRenderer") }),
              let name = runsText(header.object("accountName")) else { return nil }
        let handle = runsText(header.object("channelHandle")) ?? runsText(header.object("email")) ?? ""
        let photo = header.object("accountPhoto")?.objects("thumbnails").last?.string("url")
        return YouTubeAccountInfo(name: name, handle: handle, photoURL: photo.flatMap(URL.init(string:)))
    }

    /// Playlist cards of the library grid. The "New playlist" card and podcast lists are left out.
    /// The playlists of a "Save to playlist" answer (`playlistAddToOptionRenderer`). Liked Music and
    /// Watch Later are left out: songs go there by being liked or saved, not added.
    static func addToPlaylistOptions(_ response: JSONObject) -> [YouTubePlaylistOption] {
        var options = [YouTubePlaylistOption]()
        var seen = Set<String>()
        walkJSON(response) { node in
            guard let option = node.object("playlistAddToOptionRenderer"), let id = option.string("playlistId"),
                  !["LM", "WL"].contains(id), seen.insert(id).inserted else { return }
            options.append(YouTubePlaylistOption(playlistID: id, title: runsText(option.object("title")) ?? "Playlist",
                                                 containsAll: option.string("containsSelectedVideos") == "ALL"))
        }
        return options
    }

    /// What `browse/edit_playlist` takes to add [videoIDs] to [playlistID] (with or without its `VL`
    /// or app prefix): one `ACTION_ADD_VIDEO` for each, in order.
    static func addToPlaylistBody(_ videoIDs: [String], playlistID: String) -> JSONObject {
        var bare = playlistID.hasPrefix(YouTubeIDs.playlist) ? String(playlistID.dropFirst(YouTubeIDs.playlist.count)) : playlistID
        if bare.hasPrefix("VL") { bare = String(bare.dropFirst(2)) }
        return ["playlistId": bare, "actions": videoIDs.map { ["action": "ACTION_ADD_VIDEO", "addedVideoId": $0] }]
    }

    static func libraryPlaylists(_ response: JSONObject) -> [Music] {
        var playlists = [Music]()
        walkJSON(response) { node in
            guard let card = node.object("musicTwoRowItemRenderer"), let titleRun = card.object("title")?.objects("runs").first else { return }
            let browseID = (titleRun.object("navigationEndpoint") ?? card.object("navigationEndpoint"))?
                .object("browseEndpoint")?.string("browseId") ?? ""
            guard browseID.hasPrefix("VL"), !browseID.hasPrefix("VLSE"), let title = titleRun.string("text") else { return }
            let subtitleRuns = card.object("subtitle")?.objects("runs") ?? []
            let owner = subtitleRuns.count >= 3 ? subtitleRuns.first?.string("text") : nil
            let image = card.object("thumbnailRenderer")?.object("musicThumbnailRenderer")?.object("thumbnail")?
                .objects("thumbnails").last?.string("url")
            playlists.append(Music(
                id: YouTubeIDs.playlist + browseID.dropFirst(2), title: title, subtitle: runsText(card.object("subtitle")) ?? "",
                kind: .playlist, imageURL: image.flatMap { largestImage($0, videoID: "") }, owner: owner
            ))
        }
        return playlists
    }
}
