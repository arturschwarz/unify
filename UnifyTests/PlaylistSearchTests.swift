import XCTest

/// Searching within a playlist's page, and taking songs out of a local playlist while a search narrows it.
@MainActor
final class PlaylistSearchTests: XCTestCase {
    private func song(_ id: String, _ title: String, by artist: String, on album: String = "") -> Music {
        Music(id: "ytm:track:\(id)", title: title, subtitle: artist, kind: .track, album: album)
    }

    func testTitleArtistAndAlbumAreSearchedWithoutCaseOrAccents() {
        let songs = [
            song("a", "Café del Mar", by: "Energy 52"),
            song("b", "Blinding Lights", by: "The Weeknd", on: "After Hours"),
            song("c", "Save Your Tears", by: "The Weeknd", on: "After Hours"),
        ]
        XCTAssertEqual(TrackSearch.places(in: songs, matching: ""), [0, 1, 2], "nothing typed: every song")
        XCTAssertEqual(TrackSearch.places(in: songs, matching: "  "), [0, 1, 2])
        XCTAssertEqual(TrackSearch.places(in: songs, matching: "cafe"), [0], "accents and case do not matter")
        XCTAssertEqual(TrackSearch.places(in: songs, matching: "WEEKND"), [1, 2], "the artist")
        XCTAssertEqual(TrackSearch.places(in: songs, matching: "after hours"), [1, 2], "the album")
        XCTAssertEqual(TrackSearch.places(in: songs, matching: "weeknd tears"), [2], "every word, anywhere")
        XCTAssertEqual(TrackSearch.places(in: songs, matching: "nothing like this"), [])
    }

    func testRemovingSongsFoundBySearchTakesOutThoseSongs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(history: ListeningHistory(file: folder.appendingPathComponent("history.json")),
                             local: LocalPlaylists(file: folder.appendingPathComponent("playlists.json")),
                             library: folder.appendingPathComponent("library.json"))
        let songs = [song("a", "Alpha", by: "One"), song("b", "Beta", by: "Two"), song("c", "Gamma", by: "One"), song("d", "Delta", by: "Three")]
        let playlist = model.createLocalPlaylist(named: "Mix", tracks: songs, opening: false)
        let item = SidebarItem.playlist(playlist.music)

        // As the page does: the search's rows mapped back to places in the whole list.
        var ordered = try XCTUnwrap(model.cachedList(for: item)).ordered(model.order(for: item))
        var places = TrackSearch.places(in: ordered, matching: "one")
        XCTAssertEqual(places.map { ordered[$0].title }, ["Alpha", "Gamma"])
        model.removeRows([places[1]], of: ordered, from: playlist.id)
        XCTAssertEqual(model.local.playlist(playlist.id)?.tracks.map(\.title), ["Alpha", "Beta", "Delta"], "Gamma, not the second song")

        // Listed backwards, too.
        model.setOrder(.reversed, for: item)
        defer { model.setOrder(.original, for: item) }
        ordered = try XCTUnwrap(model.cachedList(for: item)).ordered(model.order(for: item))
        places = TrackSearch.places(in: ordered, matching: "delta")
        model.removeRows([places[0]], of: ordered, from: playlist.id)
        XCTAssertEqual(model.local.playlist(playlist.id)?.tracks.map(\.title), ["Alpha", "Beta"])
    }
}
