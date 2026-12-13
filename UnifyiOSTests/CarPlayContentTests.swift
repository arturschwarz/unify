import XCTest

/// What CarPlay lists, checked against a model of doubles: no service and no car is involved.
@MainActor
final class CarPlayContentTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unify-carplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func model() -> AppModel {
        AppModel(history: ListeningHistory(file: folder.appendingPathComponent("history.json")),
                 local: LocalPlaylists(file: folder.appendingPathComponent("playlists.json")))
    }

    private func track(_ id: String) -> Music {
        Music(id: id, title: id, subtitle: "Artist", kind: .track)
    }

    func testTheLibraryListsTheLocalPlaylistsWithTheirSongCounts() {
        let model = model()
        let road = model.createLocalPlaylist(named: "Road Trip", tracks: [track("ytm:track:a"), track("ytm:track:b")], opening: false)
        let library = model.carPlayLibrary()
        let local = try? XCTUnwrap(library.first { $0.title == SidebarSection.local.title })
        XCTAssertEqual(local?.rows, [.page(.playlist(road.music), detail: "2 songs")])
        XCTAssertFalse(library.contains { $0.title == SidebarSection.spotify.title }, "no section for an account that is not signed in")
        XCTAssertFalse(library.contains { $0.rows.isEmpty }, "empty sections are left out")
    }

    func testHomeOffersThePlaylistsPlayedAndTheSongsHeard() {
        let model = model()
        let road = model.createLocalPlaylist(named: "Road Trip", tracks: [track("ytm:track:a")], opening: false)
        let a = track("ytm:track:a"), b = track("ytm:track:b")
        model.history.record(a, context: road.music, at: Date(timeIntervalSinceNow: -60))
        model.history.record(b, context: nil)
        let home = model.carPlayHome()
        XCTAssertEqual(home.first?.title, "Jump Back In")
        XCTAssertEqual(home.first?.rows.first, .page(.playlist(road.music), detail: model.subtitle(of: .playlist(road.music))))
        let recent = home.first { $0.title == "Recently Played" }
        XCTAssertEqual(recent?.rows, [.track(b), .track(a)], "the latest first")
        XCTAssertEqual(recent?.tracks, [b, a], "a song chosen plays with the others of its section")
    }

    func testAnEmptyModelHasNothingToShow() {
        XCTAssertEqual(model().carPlayHome(), [])
    }

    func testListsAreCutToWhatTheCarShows() {
        let songs = (0..<5).map { track("ytm:track:\($0)") }
        let sections = [
            CarPlaySection(title: "A", rows: songs.prefix(3).map { .track($0) }),
            CarPlaySection(title: "Empty", rows: []),
            CarPlaySection(title: "B", rows: songs.suffix(2).map { .track($0) }),
            CarPlaySection(title: "C", rows: [.track(songs[0])]),
        ]
        let four = CarPlaySection.limited(sections, to: 4, sections: 10)
        XCTAssertEqual(four.map(\.title), ["A", "B"])
        XCTAssertEqual(four.map(\.rows.count), [3, 1], "the rows past the limit are dropped across sections")
        XCTAssertEqual(CarPlaySection.limited(sections, to: 100, sections: 2).map(\.title), ["A", "B"], "as many sections as the car takes")
    }
}
