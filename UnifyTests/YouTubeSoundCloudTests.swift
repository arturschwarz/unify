import XCTest

/// Parsers and scoring checked with hand-built answers (doubles). Nothing here talks to the services.
final class YouTubeSoundCloudTests: XCTestCase {
    private func row(title: String, videoID: String, columns: [[String]], duration: String? = nil) -> JSONObject {
        func column(_ texts: [String]) -> JSONObject {
            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": texts.map { ["text": $0] }]]]
        }
        var renderer: JSONObject = [
            "flexColumns": [
                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [[
                    "text": title, "navigationEndpoint": ["watchEndpoint": ["videoId": videoID]],
                ]]]]],
            ] + columns.map(column),
        ]
        if let duration {
            renderer["fixedColumns"] = [["musicResponsiveListItemFixedColumnRenderer": ["text": ["runs": [["text": duration]]]]]]
        }
        return ["musicResponsiveListItemRenderer": renderer]
    }

    func testPlaylistsAreReadFromASearch() {
        func found(_ browseID: String, _ title: String) -> JSONObject {
            let columns = [[title], ["Redlist Decades", " • ", "354M views"]].map { texts -> JSONObject in
                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": texts.map { ["text": $0] }]]]
            }
            return ["musicResponsiveListItemRenderer": [
                "flexColumns": columns, "navigationEndpoint": ["browseEndpoint": ["browseId": browseID]],
                "thumbnail": ["musicThumbnailRenderer": ["thumbnail": ["thumbnails": [["url": "https://yt3.example/cover=s192"]]]]],
            ]]
        }
        let rows = YouTubeParsing.playlistRows(["contents": [
            found("VLPL90s", "90's Hits"), found("VLPL90s", "90's Hits"), found("VLSE", "Episodes"), found("UCartist", "An artist"),
            row(title: "A song", videoID: "abc", columns: [["Someone"]]),
        ]])
        XCTAssertEqual(rows.map(\.id), [YouTubeIDs.playlist + "PL90s"], "once each, and playlists only")
        XCTAssertEqual(rows.first?.title, "90's Hits")
        XCTAssertEqual(rows.first?.subtitle, "Redlist Decades • 354M views")
        XCTAssertEqual(rows.first?.kind, .playlist)
        XCTAssertNotNil(rows.first?.imageURL)
    }

    func testYouTubesBotCheckIsRecognised() {
        XCTAssertTrue(YouTubeFailure.isBotCheck(reason: "Sign in to confirm you’re not a bot"))
        XCTAssertFalse(YouTubeFailure.isBotCheck(reason: "Sign in to confirm your age"))
        XCTAssertEqual(YouTubeFailure.refused.status, YouTubeFailure.botCheck)
    }

    func testAFailedStreamNamesWhyTheAccountCouldNotHelp() {
        let anonymous = YouTubeFailure(message: "YouTube gave no audio address without a proof-of-origin token.", status: "OK")
        let token = YouTubeFailure.explained(anonymous, accountFailure: PoTokenFailure(message: "The token page did not answer."))
        XCTAssertEqual(token.message, "YouTube gives this song’s audio only with a proof-of-origin token, and Unify could not make one: The token page did not answer.")
        XCTAssertEqual(token.status, "OK")
        let other = YouTubeFailure.explained(anonymous, accountFailure: YouTubeFailure(message: "Video unavailable."))
        XCTAssertEqual(other.message, "YouTube gave no audio address without a proof-of-origin token. Your YouTube account could not open it either: Video unavailable.")
    }

    func testTrackRowReadsArtistAndDuration() throws {
        let answer: JSONObject = ["contents": [row(title: "Get Lucky", videoID: "abc123", columns: [["Song", " • ", "Daft Punk", " • ", "6:09"]])]]
        let tracks = YouTubeParsing.trackRows(answer)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.id, "ytm:track:abc123")
        XCTAssertEqual(track.subtitle, "Daft Punk")
        XCTAssertEqual(track.durationMs, 369_000)
        XCTAssertEqual(track.imageURL?.absoluteString, "https://i.ytimg.com/vi/abc123/hqdefault.jpg")
    }

    func testTrackRowSkipsPlayCounts() throws {
        let answer = row(title: "Song", videoID: "v1", columns: [["Singer"], ["233M plays"]], duration: "3:20")
        let track = try XCTUnwrap(YouTubeParsing.trackRows(answer).first)
        XCTAssertEqual(track.subtitle, "Singer")
        XCTAssertEqual(track.durationMs, 200_000)
    }

    func testAudioFormatsKeepAACOnlyAndPreferKnownLength() {
        let answer: JSONObject = ["streamingData": ["adaptiveFormats": [
            ["itag": 251, "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 160_000, "url": "https://a"],
            ["itag": 139, "mimeType": "audio/mp4; codecs=\"mp4a.40.5\"", "bitrate": 48_000, "url": "https://b", "contentLength": "1000"],
            ["itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 130_000, "url": "https://c"],
            ["itag": 137, "mimeType": "video/mp4; codecs=\"avc1\"", "bitrate": 4_000_000, "url": "https://d"],
        ]]]
        let formats = YouTubeParsing.audioFormats(answer)
        XCTAssertEqual(Set(formats.map(\.itag)), [139, 140])
        XCTAssertEqual(YouTubeParsing.preferredOrder(formats).map(\.itag), [139, 140])
    }

    func testMatcherPrefersTheStudioRecording() {
        let query = MatchQuery(key: "spotify:track:x", title: "Get Lucky (feat. Pharrell Williams)", artists: "Daft Punk, Pharrell Williams",
                               durationMs: 369_000)
        let studio = Music(id: "ytm:track:1", title: "Get Lucky", subtitle: "Daft Punk", kind: .track, durationMs: 368_000)
        let live = Music(id: "ytm:track:2", title: "Get Lucky (Live)", subtitle: "Daft Punk", kind: .track, durationMs: 369_000)
        let cover = Music(id: "ytm:track:3", title: "Get Lucky", subtitle: "Some Cover Band", kind: .track, durationMs: 250_000)
        XCTAssertEqual(TrackMatcher.bestMatch(query, songs: [live, cover, studio], videos: [])?.music.id, "ytm:track:1")
        XCTAssertNil(TrackMatcher.bestMatch(query, songs: [Music(id: "ytm:track:4", title: "Something Else", subtitle: "Nobody", kind: .track)], videos: []))
    }

    func testMatcherRefusesTheSameTitleByAnotherArtist() {
        func song(_ id: String, _ title: String, _ artist: String, _ ms: Int) -> Music {
            Music(id: "ytm:track:\(id)", title: title, subtitle: artist, kind: .track, durationMs: ms)
        }
        let gravity = MatchQuery(key: "k", title: "Gravity", artists: "Alexander, LAUTRE.", durationMs: 192_111)
        let other = song("1", "Gravity", "Alex Alexander", 201_000)
        XCTAssertNil(TrackMatcher.bestMatch(gravity, songs: [other], videos: []))
        for right in [song("2", "Gravity", "Alexander & LAUTRE.", 193_000), song("2", "Gravity", "Alexander und LAUTRE.", 193_000),
                      song("2", "Alexander & LAUTRE. - Gravity", "Tribal Trap", 193_000), song("2", "Alexander | Gravity", "Uploads", 193_000)] {
            let match = TrackMatcher.bestMatch(gravity, songs: [other], videos: [right])
            XCTAssertEqual(match?.music.id, right.id, right.title)
            XCTAssertTrue(TrackMatcher.isCertain(gravity, match), right.title)
        }
        XCTAssertEqual(TrackMatcher.searchTexts(gravity), ["Gravity Alexander LAUTRE.", "Gravity Alexander"])
        // The song's own title, repeated, is no proof of the artist.
        XCTAssertNil(TrackMatcher.bestMatch(gravity, songs: [], videos: [song("3", "Gravity | Gravity", "Someone", 193_000)]))
    }

    func testMatcherFindsTheRemixAskedFor() {
        let query = MatchQuery(key: "k", title: "Singularity - Altare Remix", artists: "REMNANT.exe, Altare", durationMs: 236_000)
        let original = Music(id: "ytm:track:1", title: "Singularity", subtitle: "REMNANT.exe", kind: .track, durationMs: 236_000)
        let otherRemix = Music(id: "ytm:track:2", title: "Singularity (Someone Remix)", subtitle: "REMNANT.exe", kind: .track, durationMs: 236_000)
        let remix = Music(id: "ytm:track:3", title: "REMNANT.exe - Singularity (Altare Remix)", subtitle: "REMNANT.exe", kind: .track, durationMs: 237_000)
        XCTAssertEqual(TrackMatcher.bestMatch(query, songs: [original, otherRemix], videos: [remix])?.music.id, "ytm:track:3")
        XCTAssertEqual(TrackMatcher.searchTexts(query).first, "Singularity - Altare Remix REMNANT.exe Altare")
    }

    func testMatcherNormalizesAccentsAndSuffixes() {
        XCTAssertEqual(TrackMatcher.normalize("Beyoncé & Jay-Z"), "beyonce and jay z")
        XCTAssertEqual(TrackMatcher.coreTitle("Song - Remastered 2011"), "Song")
        XCTAssertEqual(TrackMatcher.coreTitle("Song (feat. X) [Live]"), "Song")
    }

    func testMergeVideoUploadsKeepsOfficialArtists() {
        let songs = [Music(id: "ytm:track:1", title: "A", subtitle: "Artist", kind: .track)]
        let videos = [
            Music(id: "ytm:track:2", title: "B", subtitle: "Artist", kind: .track),
            Music(id: "ytm:track:3", title: "A cover", subtitle: "Stranger", kind: .track),
        ]
        XCTAssertEqual(YouTubeParsing.mergeVideoUploads(songs: songs, videos: videos).map(\.id), ["ytm:track:1", "ytm:track:2"])
    }

    func testLibraryPlaylistsLeaveOutNewPlaylistCard() {
        let answer: JSONObject = ["items": [
            ["musicTwoRowItemRenderer": ["title": ["runs": [["text": "Liked Music", "navigationEndpoint": ["browseEndpoint": ["browseId": "VLLM"]]]]],
                                         "subtitle": ["runs": [["text": "Auto playlist"]]]]],
            ["musicTwoRowItemRenderer": ["title": ["runs": [["text": "Mine", "navigationEndpoint": ["browseEndpoint": ["browseId": "VLPL123"]]]]],
                                         "subtitle": ["runs": [["text": "Me"], ["text": " • "], ["text": "12 songs"]]]]],
            ["musicTwoRowItemRenderer": ["title": ["runs": [["text": "New playlist", "navigationEndpoint": ["browseEndpoint": ["browseId": "FEnew"]]]]]]],
        ]]
        let playlists = YouTubeParsing.libraryPlaylists(answer)
        XCTAssertEqual(Set(playlists.map(\.id)), ["ytm:playlist:LM", "ytm:playlist:PL123"])
        XCTAssertEqual(playlists.first { $0.id == "ytm:playlist:PL123" }?.owner, "Me")
    }

    func testSapisidHashAndCookies() {
        XCTAssertEqual(sapisidHash(sapisid: "abc", origin: "https://music.youtube.com", now: 1_700_000_000),
                       "SAPISIDHASH 1700000000_" + sha1Hex("1700000000 abc https://music.youtube.com"))
        let merged = mergeCookies("A=1; SAPISID=x; B=2", setCookies: ["B=3; Path=/", "A=; Max-Age=0", "C=4"])
        XCTAssertEqual(merged, "SAPISID=x; B=3; C=4")
        XCTAssertEqual(cookieValue(merged, "SAPISID"), "x")
        XCTAssertEqual(delegatedPageID("page||account"), "page")
        XCTAssertNil(delegatedPageID("account||"))
    }

    func testSoundCloudPrefersProgressiveAndSkipsPreviewsAndEncryption() {
        let transcodings: [JSONObject] = [
            ["url": "https://hls-opus", "format": ["protocol": "hls", "mime_type": "audio/ogg; codecs=\"opus\""]],
            ["url": "https://hls-aac", "format": ["protocol": "hls", "mime_type": "audio/mp4; codecs=\"mp4a.40.2\""]],
            ["url": "https://preview", "snipped": true, "format": ["protocol": "progressive", "mime_type": "audio/mpeg"]],
            ["url": "https://encrypted", "format": ["protocol": "ctr-encrypted-hls", "mime_type": "audio/mp4"]],
            ["url": "https://mp3", "format": ["protocol": "progressive", "mime_type": "audio/mpeg"]],
        ]
        XCTAssertEqual(SoundCloudParsing.preferredTranscodings(transcodings).compactMap { $0.string("url") }, ["https://mp3", "https://hls-aac"])
    }

    func testSoundCloudTokenClaimsAndClientID() throws {
        func base64URL(_ object: JSONObject) -> String {
            jsonData(object).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let token = "\(base64URL(["alg": "none"])).\(base64URL(["exp": 1_900_000_000, "client_id": "web"])).sig"
        XCTAssertEqual(SoundCloudParsing.tokenExpiry(token), Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(SoundCloudParsing.tokenClaims(token)?.string("client_id"), "web")
        XCTAssertNil(SoundCloudParsing.tokenClaims("opaque"))
        XCTAssertEqual(SoundCloudParsing.clientID(in: "a,client_id:\"abcdefghijklmnopqrstuvwxyz012345\",b"), "abcdefghijklmnopqrstuvwxyz012345")
        let answer = try SoundCloudParsing.tokenAnswer(["access_token": "new", "expires_in": 3600], now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(answer.expiresAt, Date(timeIntervalSince1970: 3600))
        XCTAssertNil(answer.refreshToken)
        XCTAssertTrue(SoundCloudSession(token: "t", expiresAt: Date(timeIntervalSinceNow: 30)).expiresSoon())
    }

    private func sha1Hex(_ text: String) -> String {
        Data(Insecure.SHA1.hash(data: Data(text.utf8))).hex
    }
}

import CryptoKit
