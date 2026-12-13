import XCTest

/// The library features kept on this Mac, checked with hand-built files and values. Nothing here
/// talks to the services.
@MainActor
final class LibraryTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: CSV

    /// The bytes the Android app's `PlaylistCsv.export` writes for these tracks (see its `csvKeepsSourcesAndReferences`).
    private let androidExport = "playlist,source,id,title,artists,album,duration_ms,image_url,url\r\n"
        + "\"Mix, été\",spotify,spotify:track:4uLU6hMCjMI75M1A2tKUQC,\"Never, \"\"Gonna\"\"\",Rick Astley,Whenever,213000,https://i.scdn.co/image/ab67616d0000b273abc,https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC\r\n"
        + "\"Mix, été\",youtube_music,ytm:track:dQw4w9WgXcQ,\"Line\nbreak\",Artist,,212000,,https://music.youtube.com/watch?v=dQw4w9WgXcQ\r\n"
        + "\"Mix, été\",soundcloud,sc:track:12345,Cloud,Someone,,,,\r\n"
        + "\"Mix, été\",local,local:track:12,Local,Me,,,,content://media/external/audio/media/12\r\n"
        + "\"Mix, été\",spotify,spotify:local:Artist:Album:Title:180,Title,Artist,,180000,,\r\n"

    func testImportsTheAndroidExport() throws {
        let imported = try PlaylistCSV.read(Data(androidExport.utf8), fallbackName: "fallback")
        XCTAssertEqual(imported.name, "Mix, été")
        XCTAssertEqual(imported.tracks.map(\.id),
                       ["spotify:track:4uLU6hMCjMI75M1A2tKUQC", "ytm:track:dQw4w9WgXcQ", "sc:track:12345"])
        XCTAssertEqual(imported.skipped, 2, "the phone's files cannot play on the Mac")
        let first = try XCTUnwrap(imported.tracks.first)
        XCTAssertEqual(first.title, "Never, \"Gonna\"")
        XCTAssertEqual(first.subtitle, "Rick Astley")
        XCTAssertEqual(first.album, "Whenever")
        XCTAssertEqual(first.durationMs, 213_000)
        XCTAssertEqual(first.imageURL?.absoluteString, "https://i.scdn.co/image/ab67616d0000b273abc")
        XCTAssertEqual(imported.tracks[1].title, "Line\nbreak")
        XCTAssertEqual(imported.tracks.map(\.source), [.spotify, .youtubeMusic, .soundCloud])
    }

    func testExportWritesWhatTheAndroidAppWrites() throws {
        let imported = try PlaylistCSV.read(Data(androidExport.utf8), fallbackName: "fallback")
        let written = PlaylistCSV.write(name: imported.name, tracks: imported.tracks)
        // The Android export's rows for the songs the Mac plays, byte for byte.
        let expected = androidExport.components(separatedBy: "\r\n").prefix(4).joined(separator: "\r\n") + "\r\n"
        XCTAssertEqual(written, expected)
        XCTAssertEqual(try PlaylistCSV.read(written, fallbackName: "x"), PlaylistCSV.Imported(name: "Mix, été", tracks: imported.tracks, skipped: 0),
                       "read back as written")
    }

    func testExportLinksAudioFilesToWhereTheyAre() {
        let file = Music(id: "file:track:abc", title: " Demo ", subtitle: "Me", kind: .track, durationMs: 1000)
        let written = PlaylistCSV.write(name: "Mine", tracks: [file]) { _ in URL(fileURLWithPath: "/Users/me/Music/Demo Song.m4a") }
        XCTAssertEqual(written.components(separatedBy: "\r\n")[1],
                       "Mine,local,file:track:abc,\" Demo \",Me,,1000,,file:///Users/me/Music/Demo%20Song.m4a",
                       "spaces at an end are quoted, as the Android app does")
    }

    func testImportReadsOtherLineEndingsABOMAndMovedColumns() throws {
        let unix = try PlaylistCSV.read("\u{FEFF}Title,ID,image_url\nSong,ytm:track:abc,http://insecure/a.jpg\n\n", fallbackName: "File name")
        XCTAssertEqual(unix.name, "File name", "without a playlist column the file names it")
        XCTAssertEqual(unix.tracks.map(\.title), ["Song"])
        XCTAssertNil(unix.tracks.first?.imageURL, "only https pictures are used")
        XCTAssertEqual(PlaylistCSV.parse("a,b\r\nc,\"d\r\ne\"\r\n"), [["a", "b"], ["c", "d\r\ne"]])
    }

    func testImportRefusesForeignAndEmptyFiles() {
        XCTAssertThrowsError(try PlaylistCSV.read("name,artist\nA,B\n", fallbackName: "x")) {
            XCTAssertEqual($0.localizedDescription, "This file is not an exported playlist.")
        }
        XCTAssertThrowsError(try PlaylistCSV.read("", fallbackName: "x"))
        XCTAssertThrowsError(try PlaylistCSV.read("id,title\nspotify:album:x,Album\nsc:track:nope,Bad\nytm:track:,Empty\n", fallbackName: "x"))
        XCTAssertThrowsError(try PlaylistCSV.read(Data([0xff, 0xfe, 0x00]), fallbackName: "x"))
    }

    func testImportedPlaylistsSurviveARestart() {
        let file = folder.appendingPathComponent("playlists.json")
        let store = LocalPlaylists(file: file)
        let added = store.add(name: "Road", tracks: [track("ytm:track:1")])
        XCTAssertEqual(added.music.source, .local)
        XCTAssertEqual(added.music.subtitle, "1 song")
        let again = LocalPlaylists(file: file)
        XCTAssertEqual(again.all, [added])
        again.remove(added.id)
        XCTAssertEqual(LocalPlaylists(file: file).all, [])
    }

    func testSongsAreAddedOnceAndRemovedFromALocalPlaylist() {
        let file = folder.appendingPathComponent("playlists.json")
        let store = LocalPlaylists(file: file)
        let id = store.add(name: "Essentials", tracks: [track("ytm:track:a"), track("ytm:track:b")]).id
        store.add([track("ytm:track:b"), track("spotify:track:c"), track("spotify:track:c")], to: id)
        XCTAssertEqual(store.playlist(id)?.tracks.map(\.id), ["ytm:track:a", "ytm:track:b", "spotify:track:c"])
        XCTAssertTrue(store.playlist(id)?.contains(track("spotify:track:c")) == true)
        store.remove([track("ytm:track:a"), track("sc:track:9")], from: id)
        XCTAssertEqual(LocalPlaylists(file: file).playlist(id)?.tracks.map(\.id), ["ytm:track:b", "spotify:track:c"], "kept on disk")
    }

    func testRemovingRowsInThePlaylistsPageFollowsItsOrder() {
        let model = model()
        let id = model.local.add(name: "Essentials", tracks: ["a", "b", "a", "c"].map { track($0) }).id
        let page = SidebarItem.playlist(model.local.playlist(id)!.music)
        // The second "a" only: the first copy stays.
        model.removeRows([2], from: id)
        XCTAssertEqual(model.local.playlist(id)?.tracks.map(\.id), ["a", "b", "c"])

        model.setOrder(.recentlyAdded, for: page)
        defer { model.setOrder(.original, for: page) }
        let shown = TrackList(tracks: model.local.playlist(id)!.tracks).ordered(.recentlyAdded)
        XCTAssertEqual(shown.map(\.id), ["c", "b", "a"])
        model.removeRows([0], from: id)
        XCTAssertEqual(model.local.playlist(id)?.tracks.map(\.id), ["a", "b"], "the row seen is the one removed")
        XCTAssertEqual(page, .playlist(model.local.playlist(id)!.music), "still the same page with another song count")
    }

    func testBackReturnsToEachPageLeftAndPassesOverPagesGone() {
        let model = model()
        let mix = model.local.add(name: "Mix", tracks: [track("a")])
        let gone = model.local.add(name: "Gone", tracks: [track("b")])
        XCTAssertFalse(model.canGoBack, "nothing before the first page")

        model.open(.playlist(mix.music))
        model.open(.playlist(gone.music))
        model.selection = .search // as the sidebar sets it
        model.openArtist("Adele", of: track("c"))
        model.open(.artist(ArtistRef(name: "adele")))
        XCTAssertTrue(model.canGoBack)

        model.goBack()
        XCTAssertEqual(model.selection, .search, "the same page opened again is not a step")
        model.removeLocalPlaylist(gone.id)
        model.goBack()
        XCTAssertEqual(model.selection, .playlist(mix.music), "a playlist removed meanwhile is passed over")
        model.goBack()
        XCTAssertEqual(model.selection, .home)
        XCTAssertFalse(model.canGoBack)
        model.goBack()
        XCTAssertEqual(model.selection, .home, "nothing further back")
    }

    func testBackFromTheSearchClearsIt() {
        let model = model()
        let mix = model.local.add(name: "Mix", tracks: [track("a")])
        model.open(.playlist(mix.music))
        model.searchQuery = "adele"
        model.open(.search)
        model.openArtist("Adele", of: track("b"))

        model.goBack()
        XCTAssertEqual(model.selection, .search)
        XCTAssertEqual(model.searchQuery, "adele", "back to the results, still there")
        XCTAssertEqual(model.searchResets, 0)

        model.goBack()
        XCTAssertEqual(model.selection, .playlist(mix.music))
        XCTAssertEqual(model.searchQuery, "", "leaving the results clears the search")
        XCTAssertEqual(model.searchResets, 1, "and closes the header's field")
    }

    func testRemovingRowsOfAListSortedByAColumnTakesOutTheSongSeen() {
        let model = model()
        let id = model.local.add(name: "Mix", tracks: [track("b", artist: "Zed"), track("c", artist: "Ann"), track("a", artist: "Max")]).id
        let page = SidebarItem.playlist(model.local.playlist(id)!.music)
        model.setOrder(.column(.artist, ascending: true), for: page)
        defer { model.setOrder(.original, for: page) }
        XCTAssertEqual(model.cachedList(for: page)?.ordered(model.order(for: page)).map(\.id), ["c", "a", "b"])
        model.removeRows([1], from: id)
        XCTAssertEqual(model.local.playlist(id)?.tracks.map(\.id), ["b", "c"], "Max, the second row shown")
    }

    func testANewPlaylistStartsEmptyAndOpens() {
        let model = model()
        let named = model.createLocalPlaylist(named: "  Road Trip ")
        XCTAssertEqual(named.name, "Road Trip")
        XCTAssertEqual(named.tracks, [])
        XCTAssertEqual(model.selection, .playlist(named.music))
        XCTAssertEqual(model.createLocalPlaylist(named: " ").name, "New Playlist")
        XCTAssertEqual(model.local.all.map(\.name), ["Road Trip", "New Playlist"])
    }

    func testALocalPlaylistIsRenamedOnItsPageAndOnDisk() {
        let model = model()
        let made = model.createLocalPlaylist(named: "Road Trip")
        model.renameLocalPlaylist(made.id, to: "  Summer  ")
        XCTAssertEqual(model.local.playlist(made.id)?.name, "Summer")
        guard case .playlist(let shown) = model.selection else { return XCTFail("the playlist's page stays open") }
        XCTAssertEqual(shown.title, "Summer", "the open page shows the new name")
        XCTAssertEqual(LocalPlaylists(file: folder.appendingPathComponent("playlists.json")).playlist(made.id)?.name, "Summer")
        model.renameLocalPlaylist(made.id, to: "   ")
        XCTAssertEqual(model.local.playlist(made.id)?.name, "Summer", "a blank name changes nothing")
    }

    func testANewPlaylistCanStartWithSongsWithoutOpening() {
        let model = model()
        let before = model.selection
        let songs = [track("ytm:track:a"), track("ytm:track:b"), track("ytm:track:a")]
        let made = model.createLocalPlaylist(named: "Mix", tracks: songs, opening: false)
        XCTAssertEqual(made.tracks.map(\.id), ["ytm:track:a", "ytm:track:b"], "each song once")
        XCTAssertEqual(model.local.playlist(made.id)?.tracks.map(\.id), ["ytm:track:a", "ytm:track:b"])
        XCTAssertEqual(model.selection, before, "the page shown stays")
    }

    func testAnUnreadableFileIsKeptAside() throws {
        let file = folder.appendingPathComponent("playlists.json")
        try Data("not json".utf8).write(to: file)
        let store = LocalPlaylists(file: file)
        XCTAssertEqual(store.all, [])
        store.add(name: "New", tracks: [])
        XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("unreadable"), encoding: .utf8), "not json")
    }

    // MARK: Sorting

    private func track(_ id: String, artist: String = "Artist", seconds: Int = 200) -> Music {
        Music(id: id, title: id, subtitle: artist, kind: .track, durationMs: seconds * 1000)
    }

    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    func testRecentlyAddedGoesByDates() {
        let list = TrackList(tracks: ["a", "b", "c", "d", "e"].map { track($0) },
                             addedAt: [date(10), date(30), nil, date(30), date(20)])
        XCTAssertEqual(list.ordered(.original).map(\.id), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(list.ordered(.recentlyAdded).map(\.id), ["b", "d", "e", "a", "c"], "ties keep their order, undated last")
        XCTAssertEqual(list.ordered(.reversed).map(\.id), ["e", "d", "c", "b", "a"])
    }

    func testColumnsSortBothWaysWithEqualAndMissingValuesInPlace() {
        var songs = [track("b", artist: "émile", seconds: 180), track("a", artist: "Zoe", seconds: 0),
                     track("c", artist: "", seconds: 240), track("d", artist: "émile", seconds: 180)]
        songs[0].title = "Track 10"; songs[1].title = "track 9"; songs[2].title = "Album"; songs[3].title = "Échelle"
        songs[0].album = "X"
        let list = TrackList(tracks: songs)
        XCTAssertEqual(list.ordered(.column(.title, ascending: true)).map(\.id), ["c", "d", "a", "b"],
                       "case, accents and numbers as Finder sorts them")
        XCTAssertEqual(list.ordered(.column(.title, ascending: false)).map(\.id), ["b", "a", "d", "c"])
        XCTAssertEqual(list.ordered(.column(.artist, ascending: true)).map(\.id), ["b", "d", "a", "c"],
                       "equal artists keep the list's order, a missing one goes last")
        XCTAssertEqual(list.ordered(.column(.artist, ascending: false)).map(\.id), ["a", "b", "d", "c"], "last going down too")
        XCTAssertEqual(list.ordered(.column(.album, ascending: false)).map(\.id), ["b", "a", "c", "d"])
        XCTAssertEqual(list.ordered(.column(.duration, ascending: true)).map(\.id), ["b", "d", "c", "a"], "an unknown length last")
        XCTAssertEqual(list.ordered(.column(.duration, ascending: false)).map(\.id), ["c", "b", "d", "a"])
    }

    func testOrdersAreSavedByName() {
        let all = TrackOrder.listOrders + TrackColumn.allCases.flatMap { [TrackOrder.column($0, ascending: true), .column($0, ascending: false)] }
        for order in all { XCTAssertEqual(TrackOrder(rawValue: order.rawValue), order) }
        XCTAssertEqual(TrackOrder.recentlyAdded.rawValue, "recentlyAdded", "saved before the column sorts")
        XCTAssertEqual(TrackOrder.column(.duration, ascending: false).rawValue, "duration-descending")
        XCTAssertNil(TrackOrder(rawValue: "tempo"))
    }

    func testRecentlyAddedWithoutDatesFollowsWhereNewSongsGo() {
        let tracks = ["a", "b", "c"].map { track($0) }
        XCTAssertEqual(TrackList(tracks: tracks).ordered(.recentlyAdded).map(\.id), ["c", "b", "a"], "playlists add at the end")
        XCTAssertEqual(TrackList(tracks: tracks, newestFirst: true).ordered(.recentlyAdded).map(\.id), ["a", "b", "c"],
                       "likes list the newest first")
    }

    func testSpotifyPlaylistRowsCarryWhenTheyWereAdded() throws {
        let first = "spotify:track:0000000000000000000007"
        let second = "spotify:track:0000000000000000000008"
        let data = proto { list in
            list.int(2, 3)
            list.message(5) { contents in
                contents.message(3) { item in
                    item.string(1, first)
                    item.message(2) { $0.int(2, 1_700_000_000_123) }
                }
                contents.message(3) { $0.string(1, "spotify:episode:0000000000000000000009") }
                contents.message(3) { $0.string(1, second) }
            }
        }
        let page = try SpotifyDecoding.playlistPage(data)
        XCTAssertEqual(page.uris, [first, second])
        XCTAssertEqual(page.added, [date(1_700_000_000.123), nil])
    }

    func testSoundCloudLikesCarryWhenTheyWereLiked() {
        let liked: JSONObject = ["created_at": "2024-03-01T10:00:00Z", "track": ["id": 1]]
        XCTAssertEqual(SoundCloudParsing.addedDate(liked), date(1_709_287_200))
        XCTAssertNil(SoundCloudParsing.addedDate(["created_at": "2024-03-01T10:00:00Z", "kind": "track"]),
                     "a bare track's date is when it was uploaded")
    }

    // MARK: Listening history

    func testHistoryRanksTracksArtistsAndPlaylists() {
        let file = folder.appendingPathComponent("history.json")
        let history = ListeningHistory(file: file)
        let mix = Music(id: "ytm:playlist:PL1", title: "Mix", subtitle: "", kind: .playlist)
        let road = Music(id: "local:playlist:r", title: "Road", subtitle: "", kind: .playlist)
        let a = track("ytm:track:a", artist: "Daft Punk, Pharrell Williams")
        let b = track("ytm:track:b", artist: "Adele")
        let c = track("ytm:track:c", artist: "daft punk")
        history.record(a, context: mix, at: date(1_000))
        history.record(b, context: road, at: date(2_000))
        history.record(a, context: mix, at: date(3_000))
        history.record(b, context: nil, at: date(4_000))
        history.record(c, context: road, at: date(5_000))
        history.record(a, context: mix, at: date(6_000))

        XCTAssertEqual(history.recentTracks(limit: 10).map(\.id), [a.id, c.id, b.id])
        XCTAssertEqual(history.topTracks(limit: 10).map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(history.topTracks(limit: 10, since: date(4_500), atLeast: 1).map(\.id), [a.id, c.id])
        XCTAssertEqual(history.topTracks(limit: 10, atLeast: 3).map(\.id), [a.id])
        let artists = history.topArtists(limit: 10)
        XCTAssertEqual(artists.map(\.name), ["Daft Punk", "Adele"], "the first credit, whatever its capitals")
        XCTAssertEqual(artists.map(\.plays), [4, 2])
        XCTAssertEqual(history.tracks(by: "DAFT PUNK").map(\.id), [a.id, c.id])
        XCTAssertEqual(history.topPlaylists(limit: 10).map(\.id), [mix.id, road.id])
        XCTAssertEqual(history.recentPlaylists(limit: 10).map(\.id), [mix.id, road.id])

        XCTAssertEqual(ListeningHistory(file: file).plays, history.plays, "the history survives a restart")
        history.clear()
        XCTAssertEqual(ListeningHistory(file: file).plays, [])
    }

    func testJointCreditsCountForTheLeadArtistWhenKnownAlone() {
        let history = ListeningHistory(file: folder.appendingPathComponent("history.json"))
        let credits = ["Daft Punk", "Daft Punk & Paul Williams", "Daft Punk feat. Julian Casablancas",
                       "Simon & Garfunkel", "Simon & Garfunkel"]
        for (index, credit) in credits.enumerated() {
            history.record(track("ytm:track:\(index)", artist: credit), context: nil, at: date(Double(index) * 1_000))
        }
        XCTAssertEqual(history.topArtists(limit: 5).map(\.name), ["Daft Punk", "Simon & Garfunkel"])
        XCTAssertEqual(history.topArtists(limit: 5).map(\.plays), [3, 2])
        XCTAssertEqual(history.tracks(by: "Daft Punk").count, 3)
    }

    func testAnArtistShowsTheirLatestSongThatHasACover() {
        let history = ListeningHistory(file: folder.appendingPathComponent("history.json"))
        var covered = track("ytm:track:old")
        covered.imageURL = URL(string: "https://i.scdn.co/image/a")
        history.record(covered, context: nil, at: date(1_000))
        history.record(track("ytm:track:new"), context: nil, at: date(2_000))
        XCTAssertEqual(history.topArtists(limit: 1).first?.imageURL, covered.imageURL)
    }

    func testARestartedSongIsNotCountedTwice() {
        let history = ListeningHistory(file: folder.appendingPathComponent("history.json"))
        let song = track("ytm:track:a", seconds: 200)
        history.record(song, context: nil, at: date(1_000))
        history.record(song, context: nil, at: date(1_100))
        XCTAssertEqual(history.plays.count, 1, "restarted before it could have ended")
        history.record(song, context: nil, at: date(1_190))
        XCTAssertEqual(history.plays.count, 2, "played again")
    }

    func testAPlayCountsAfterTenSecondsOrHalfAShortTrack() {
        XCTAssertEqual(Player.listenThreshold(duration: 200), 10)
        XCTAssertEqual(Player.listenThreshold(duration: 12), 6)
        XCTAssertEqual(Player.listenThreshold(duration: 0), 10, "length not known yet")
    }

    // MARK: Model

    private func model() -> AppModel {
        AppModel(history: ListeningHistory(file: folder.appendingPathComponent("history.json")),
                 local: LocalPlaylists(file: folder.appendingPathComponent("playlists.json")))
    }

    func testImportingAFileAddsAndOpensThePlaylist() async throws {
        let file = folder.appendingPathComponent("Mix.csv")
        try Data(androidExport.utf8).write(to: file)
        let model = model()
        model.importPlaylists(from: [file])
        let playlist = try XCTUnwrap(model.local.all.first)
        XCTAssertEqual(model.selection, .playlist(playlist.music))
        XCTAssertEqual(model.notice?.title, "Imported With Exceptions")
        let list = try await model.trackList(for: .playlist(playlist.music))
        XCTAssertEqual(list.tracks, playlist.tracks)
        XCTAssertEqual(model.context(for: .playlist(playlist.music)), playlist.music)
        XCTAssertTrue(model.canOpen(playlist.music))

        model.removeLocalPlaylist(playlist.id)
        XCTAssertEqual(model.selection, .home)
        XCTAssertFalse(model.canOpen(playlist.music))
    }

    func testImportingAForeignFileSaysWhy() throws {
        let file = folder.appendingPathComponent("other.csv")
        try Data("a,b\n1,2\n".utf8).write(to: file)
        let model = model()
        model.importPlaylists(from: [file])
        XCTAssertEqual(model.local.all, [])
        XCTAssertEqual(model.notice?.title, "Import Failed")
        XCTAssertEqual(model.notice?.message, "other.csv: This file is not an exported playlist.")
    }

    func testPagesOfPlaylistsAndArtists() {
        let model = model()
        let liked = Music(id: "spotify:liked", title: "Liked Songs", subtitle: "Spotify", kind: .playlist)
        XCTAssertEqual(model.page(for: liked), .spotifyLiked)
        XCTAssertEqual(model.page(for: Music(id: "sc:likes", title: "Likes", subtitle: "", kind: .playlist)), .soundCloudLikes)
        XCTAssertEqual(model.page(for: Music(id: "history:artist:adele", title: "Adele", subtitle: "", kind: .artist)), .artist(ArtistRef(name: "Adele")))
        let spotify = model.page(for: Music(id: "spotify:artist:4dpARuHxo51G3z768sgnrY", title: "Adele", subtitle: "Artist", kind: .artist))
        XCTAssertEqual(spotify, .artist(ArtistRef(name: "adele")), "one page per artist, however it is reached")
        guard case .artist(let artist) = spotify else { return XCTFail("not an artist page") }
        XCTAssertEqual(artist.spotifyID, "spotify:artist:4dpARuHxo51G3z768sgnrY", "a Spotify artist is known by its URI")
        XCTAssertFalse(SidebarItem.home.isCollection)
        XCTAssertTrue(SidebarItem.spotifyLiked.isCollection)
    }

    func testSpotifyMixesAreTheOnesSpotifyMadeForYou() {
        func playlist(_ title: String, owner: String?) -> Music {
            Music(id: "spotify:playlist:x", title: title, subtitle: "", kind: .playlist, owner: owner)
        }
        XCTAssertTrue(HomePicks.isSpotifyMix(playlist("Daily Mix 1", owner: "spotify")))
        XCTAssertTrue(HomePicks.isSpotifyMix(playlist("Discover Weekly", owner: "spotify")))
        XCTAssertFalse(HomePicks.isSpotifyMix(playlist("Today's Top Hits", owner: "spotify")))
        XCTAssertFalse(HomePicks.isSpotifyMix(playlist("My Mix", owner: "someone")))
        XCTAssertEqual(HomePicks.greeting(hour: 8), "Good Morning")
        XCTAssertEqual(HomePicks.greeting(hour: 13), "Good Afternoon")
        XCTAssertEqual(HomePicks.greeting(hour: 2), "Good Evening")
    }

    // MARK: Sidebar sections

    func testSidebarOrderKeepsEverySectionOnce() {
        XCTAssertEqual(SidebarSection.arranged(from: []), SidebarSection.allCases)
        XCTAssertEqual(SidebarSection.arranged(from: ["local", "bogus", "local", "spotify"]),
                       [.local, .spotify, .youtubeMusic, .soundCloud, .files], "a section new in an update goes last")
    }

    func testSidebarMoveSkipsHiddenSections() {
        let order: [SidebarSection] = [.spotify, .youtubeMusic, .soundCloud, .local]
        let shown: Set<SidebarSection> = [.spotify, .soundCloud, .local]
        XCTAssertEqual(SidebarSection.moving(.soundCloud, by: .up, in: order, shown: shown),
                       [.soundCloud, .youtubeMusic, .spotify, .local])
        XCTAssertEqual(SidebarSection.moving(.spotify, by: .up, in: order, shown: shown), order, "already first")
        XCTAssertEqual(SidebarSection.moving(.local, by: .down, in: order, shown: shown), order, "already last")
        XCTAssertEqual(SidebarSection.moving(.local, to: .up, in: order), [.local, .spotify, .youtubeMusic, .soundCloud])
        XCTAssertEqual(SidebarSection.placing(.local, at: 0, in: order, shown: shown), [.local, .spotify, .youtubeMusic, .soundCloud])
        XCTAssertEqual(SidebarSection.placing(.spotify, at: 1, in: order, shown: shown), [.youtubeMusic, .soundCloud, .spotify, .local],
                       "second among the shown, after SoundCloud; the hidden YouTube Music keeps its place")
        XCTAssertEqual(SidebarSection.placing(.spotify, at: 9, in: order, shown: shown), [.youtubeMusic, .soundCloud, .local, .spotify])
        XCTAssertEqual(SidebarSection.moving(.spotify, to: .down, in: order), [.youtubeMusic, .soundCloud, .local, .spotify])
    }
}
