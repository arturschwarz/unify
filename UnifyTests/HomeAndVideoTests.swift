import XCTest

/// The Home page parsers and the music video choices, checked with hand-built answers (doubles).
final class HomeAndVideoTests: XCTestCase {
    private func carousel(_ title: String, _ contents: [JSONObject]) -> JSONObject {
        ["musicCarouselShelfRenderer": [
            "header": ["musicCarouselShelfBasicHeaderRenderer": ["title": ["runs": [["text": title]]]]],
            "contents": contents,
        ]]
    }

    private func page(_ sections: [JSONObject]) -> JSONObject {
        ["contents": ["singleColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": [
            "contents": sections,
        ]]]]]]]]
    }

    private func card(_ title: String, subtitle: String, endpoint: JSONObject, play: String? = nil) -> JSONObject {
        var renderer: JSONObject = [
            "title": ["runs": [["text": title]]], "subtitle": ["runs": [["text": subtitle]]], "navigationEndpoint": endpoint,
        ]
        if let play {
            renderer["thumbnailOverlay"] = ["musicItemThumbnailOverlayRenderer": ["content": ["musicPlayButtonRenderer": [
                "playNavigationEndpoint": ["watchPlaylistEndpoint": ["playlistId": play]],
            ]]]]
        }
        return ["musicTwoRowItemRenderer": renderer]
    }

    private func browse(_ id: String, _ type: String) -> JSONObject {
        ["browseEndpoint": ["browseId": id, "browseEndpointContextSupportedConfigs": ["browseEndpointContextMusicConfig": ["pageType": type]]]]
    }

    func testShelvesReadAlbumsPlaylistsArtistsAndSongs() throws {
        let song: JSONObject = ["musicResponsiveListItemRenderer": ["flexColumns": [
            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Quick", "navigationEndpoint": ["watchEndpoint": ["videoId": "q1"]]]]]]],
            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Singer"], ["text": " • "], ["text": "2.5B plays"]]]]],
        ]]]
        let answer = page([
            carousel("Albums & singles", [
                card("Record", subtitle: "Album • Band", endpoint: browse("MPREb_1", "MUSIC_PAGE_TYPE_ALBUM"), play: "OLAK5uy_a"),
                card("No button", subtitle: "Album", endpoint: browse("MPREb_2", "MUSIC_PAGE_TYPE_ALBUM")),
                card("Chill", subtitle: "Mix", endpoint: browse("VLRDCLAK5uy_b", "MUSIC_PAGE_TYPE_PLAYLIST")),
                card("Band", subtitle: "1M subscribers", endpoint: browse("UCabc", "MUSIC_PAGE_TYPE_ARTIST")),
                card("Show", subtitle: "Podcast", endpoint: browse("MPSPx", "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE")),
                card("Clip", subtitle: "Someone • 4.1M views", endpoint: ["watchEndpoint": ["videoId": "v1"]]),
            ]),
            ["musicCarouselShelfRenderer": [
                "header": ["musicCarouselShelfBasicHeaderRenderer": ["title": ["runs": [["text": "Moods"]]]]],
                "contents": [["musicNavigationButtonRenderer": [:]]],
            ]],
            carousel("Quick picks", [song]),
        ])
        let shelves = YouTubeParsing.shelves(answer)
        XCTAssertEqual(shelves.map(\.title), ["Albums & singles", "Quick picks"], "a shelf of buttons has nothing to show")
        let items = try XCTUnwrap(shelves.first?.items)
        XCTAssertEqual(items.map(\.id), ["ytm:playlist:OLAK5uy_a", "ytm:playlist:RDCLAK5uy_b", "ytm:artist:UCabc", "ytm:track:v1"])
        XCTAssertEqual(items.map(\.kind), [.album, .playlist, .artist, .track])
        XCTAssertEqual(items.first?.subtitle, "Album • Band")
        XCTAssertEqual(items.last?.subtitle, "Someone")
        XCTAssertEqual(shelves.last?.items.first?.subtitle, "Singer")
    }

    func testShelvesOfTheNextPageJoinTheirNamesakes() {
        func one(_ id: String) -> JSONObject { card(id, subtitle: "", endpoint: ["watchEndpoint": ["videoId": id]]) }
        let first = YouTubeParsing.shelves(page([carousel("Winter", [one("a")]), carousel("Hits", [one("b")])]))
        let next = YouTubeParsing.shelves(["continuationContents": ["sectionListContinuation": [
            "contents": [carousel("winter", [one("a"), one("c")])],
        ]]])
        let merged = YouTubeParsing.merged(first + next)
        XCTAssertEqual(merged.map(\.title), ["Winter", "Hits"])
        XCTAssertEqual(merged.first?.items.map(\.title), ["a", "c"])
        XCTAssertEqual(YouTubeParsing.sectionContinuation(["x": ["nextContinuationData": ["continuation": "t"]]]), "t")
    }

    func testOnlyVideosWithAPictureOfTheirOwnShowIt() {
        func row(_ id: String, _ type: String) -> JSONObject {
            ["playlistPanelVideoRenderer": ["videoId": id, "navigationEndpoint": ["watchEndpoint": [
                "watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": type]],
            ]]]]
        }
        let queue: JSONObject = ["contents": [row("other", "MUSIC_VIDEO_TYPE_ATV"), row("x", "MUSIC_VIDEO_TYPE_UGC")]]
        XCTAssertEqual(YouTubeParsing.hasMusicVideo(queue, videoID: "x"), true)
        XCTAssertEqual(YouTubeParsing.hasMusicVideo(queue, videoID: "other"), false, "a song's picture is only its cover")
        let refused: JSONObject = ["playabilityStatus": ["status": "LOGIN_REQUIRED"]]
        XCTAssertNil(YouTubeParsing.hasMusicVideo(refused, videoID: "x"), "no answer is not a no")
    }

    func testVideoFormatsAreH264UpToTheScreenHeight() {
        let answer: JSONObject = ["streamingData": ["adaptiveFormats": [
            ["itag": 313, "mimeType": "video/webm; codecs=\"vp9\"", "height": 2160, "url": "https://a"],
            ["itag": 399, "mimeType": "video/mp4; codecs=\"av01.0.08M.08\"", "height": 1080, "url": "https://b"],
            ["itag": 137, "mimeType": "video/mp4; codecs=\"avc1.640028\"", "height": 1080, "bitrate": 4_000_000, "url": "https://c"],
            ["itag": 136, "mimeType": "video/mp4; codecs=\"avc1.4d401f\"", "height": 720, "bitrate": 2_000_000, "url": "https://d"],
            ["itag": 264, "mimeType": "video/mp4; codecs=\"avc1.640032\"", "height": 1440, "bitrate": 8_000_000, "url": "https://e"],
            ["itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "url": "https://f"],
        ]]]
        let formats = YouTubeParsing.videoFormats(answer)
        XCTAssertEqual(Set(formats.map(\.itag)), [137, 136, 264])
        XCTAssertEqual(YouTubeParsing.preferredVideo(formats, maxHeight: 1080).map(\.itag), [137, 136, 264])
        XCTAssertEqual(YouTubeParsing.preferredVideo(formats, maxHeight: 480).map(\.itag), [136, 137, 264],
                       "past the height, the smallest first")
        XCTAssertEqual(YouTubeMedia.video(maxHeight: 720).formats(answer).first?.itag, 136)
        XCTAssertEqual(YouTubeMedia.audio.formats(answer).map(\.itag), [140])
    }

    func testVideoByDefaultLoadsYouTubeMusicTracksBeforeThePlayerOpens() {
        let on = VideoPreference(byDefault: true, source: .youtubeMusic, choice: nil)
        XCTAssertTrue(on.shows)
        XCTAssertTrue(on.loads(playerOnScreen: false), "ready before the large player opens")

        let off = VideoPreference(byDefault: false, source: .youtubeMusic, choice: nil)
        XCTAssertFalse(off.shows)
        XCTAssertFalse(off.loads(playerOnScreen: true))

        let other = VideoPreference(byDefault: true, source: .spotify, choice: nil)
        XCTAssertFalse(other.shows, "the setting is for YouTube Music tracks")
        XCTAssertFalse(other.loads(playerOnScreen: false))

        let asked = VideoPreference(byDefault: false, source: .spotify, choice: true)
        XCTAssertTrue(asked.loads(playerOnScreen: true))
        XCTAssertFalse(asked.loads(playerOnScreen: false), "without the setting, only while it is shown")

        let cover = VideoPreference(byDefault: true, source: .youtubeMusic, choice: false)
        XCTAssertFalse(cover.shows)
        XCTAssertTrue(cover.loads(playerOnScreen: true), "kept ready to switch back to")
    }

    func testTheSegmentIndexBecomesAPlaylistOfByteRanges() throws {
        func box(_ type: String, _ body: [UInt8]) -> [UInt8] { number(body.count + 8, 4) + Array(type.utf8) + body }
        func number(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * (size - 1 - $0))) } }
        let moov = box("moov", [0, 0])
        // Version 0: id, timescale 1000, earliest time 0, first offset 4, then two segments.
        var body = number(0, 4) + number(1, 4) + number(1000, 4) + number(0, 4) + number(4, 4) + number(0, 2) + number(2, 2)
        body += number(100, 4) + number(5000, 4) + number(0, 4)
        body += number(200, 4) + number(2500, 4) + number(0, 4)
        let sidx = box("sidx", body)
        // A fragment after the index, cut off by the end of what was read.
        let head = Data(moov + sidx + number(5000, 4) + Array("moof".utf8))
        let index = try XCTUnwrap(FragmentedMP4.segmentIndex(head: head))
        let start = Int64(moov.count + sidx.count + 4)
        XCTAssertEqual(index.initLength, Int64(moov.count))
        XCTAssertEqual(index.segments, [
            FragmentedMP4.Segment(offset: start, length: 100, duration: 5),
            FragmentedMP4.Segment(offset: start + 100, length: 200, duration: 2.5),
        ])
        let playlist = YouTubeVideoPlaylist.text(address: URL(string: "https://example.test/v?a=1")!, index: index)
        XCTAssertTrue(playlist.contains("#EXT-X-MAP:URI=\"https://example.test/v?a=1\",BYTERANGE=\"\(moov.count)@0\""))
        XCTAssertTrue(playlist.contains("#EXTINF:2.5,\n#EXT-X-BYTERANGE:200@\(start + 100)\nhttps://example.test/v?a=1\n"))
        XCTAssertTrue(playlist.contains("#EXT-X-TARGETDURATION:5\n"))
        XCTAssertNil(FragmentedMP4.segmentIndex(head: Data(moov)), "no index, no playlist")
        XCTAssertNil(FragmentedMP4.segmentIndex(head: Data(moov + sidx.prefix(30))), "a cut index is not used")
    }

    func testThePictureFollowsTheAudio() {
        XCTAssertEqual(VideoSync.correction(drift: 0.01, playing: true), .run(1))
        XCTAssertEqual(VideoSync.correction(drift: 0.1, playing: true), .run(0.95), "ahead: a little slower")
        XCTAssertEqual(VideoSync.correction(drift: -0.1, playing: true), .run(1.05), "behind: a little faster")
        XCTAssertEqual(VideoSync.correction(drift: 0.5, playing: true), .run(0.9), "never more than a tenth off")
        XCTAssertEqual(VideoSync.correction(drift: -3, playing: true), .jump, "after a seek")
        XCTAssertEqual(VideoSync.correction(drift: 0.1, playing: false), .hold)
        XCTAssertEqual(VideoSync.correction(drift: 5, playing: false), .jump, "a seek while paused shows its frame")
    }
}
