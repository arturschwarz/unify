import XCTest

/// Adding songs to a service's playlist: what is read from and sent to YouTube Music and SoundCloud.
/// Contracts only, without an account (the Spotify change is in SpotifyTests).
final class PlaylistAdditionTests: XCTestCase {
    /// The answer of `playlist/get_add_to_playlist`, cut down to what is read.
    private let saveDialog: JSONObject = [
        "contents": [[
            "addToPlaylistRenderer": [
                "playlists": [
                    ["playlistAddToOptionRenderer": [
                        "playlistId": "PLmine1", "title": ["simpleText": "Road Trip"], "containsSelectedVideos": "NONE",
                    ]],
                    ["playlistAddToOptionRenderer": [
                        "playlistId": "PLmine2", "title": ["runs": [["text": "Focus"]]], "containsSelectedVideos": "ALL",
                    ]],
                    ["playlistAddToOptionRenderer": [
                        "playlistId": "WL", "title": ["simpleText": "Watch later"], "containsSelectedVideos": "NONE",
                    ]],
                    ["playlistAddToOptionRenderer": [
                        "playlistId": "PLmine1", "title": ["simpleText": "Road Trip"], "containsSelectedVideos": "NONE",
                    ]],
                ],
            ],
        ]],
    ]

    func testTheSaveDialogListsTheAccountsPlaylists() {
        let options = YouTubeParsing.addToPlaylistOptions(saveDialog)
        XCTAssertEqual(options, [
            YouTubePlaylistOption(playlistID: "PLmine1", title: "Road Trip", containsAll: false),
            YouTubePlaylistOption(playlistID: "PLmine2", title: "Focus", containsAll: true),
        ], "Watch Later and repeats are left out")
    }

    func testAddingToAYouTubeMusicPlaylistIsOneActionPerSong() throws {
        for id in ["ytm:playlist:PLmine1", "VLPLmine1", "PLmine1"] {
            let body = YouTubeParsing.addToPlaylistBody(["a1", "b2"], playlistID: id)
            XCTAssertEqual(body.string("playlistId"), "PLmine1", id)
            let actions = body["actions"] as? [[String: String]]
            XCTAssertEqual(actions, [
                ["action": "ACTION_ADD_VIDEO", "addedVideoId": "a1"],
                ["action": "ACTION_ADD_VIDEO", "addedVideoId": "b2"],
            ])
        }
    }

    func testASoundCloudPlaylistKnowsWhoMadeIt() {
        let json: JSONObject = ["kind": "playlist", "id": 42, "title": "Mine", "track_count": 3,
                                "user": ["id": 7001, "username": "listener"]]
        let playlist = SoundCloudParsing.playlist(json)
        XCTAssertEqual(playlist?.owner, "7001")
        XCTAssertEqual(playlist?.id, "sc:playlist:42")
    }

    func testTheSoundCloudUpdateSendsEveryTrackInOrder() throws {
        let data = try SoundCloudParsing.playlistUpdate(tracks: [3, 1, 2, 1])
        let json = try parseJSONObject(data)
        let tracks = (json["playlist"] as? JSONObject)?["tracks"] as? [Int64]
        XCTAssertEqual(tracks, [3, 1, 2, 1])
    }
}
