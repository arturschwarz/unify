import XCTest

/// How Home picks new music for the listener, checked with hand-built histories and pages.
@MainActor
final class NewMusicTests: XCTestCase {
    private func song(_ id: String, by artist: String) -> Music {
        Music(id: "ytm:track:\(id)", title: id, subtitle: artist, kind: .track)
    }

    private func release(_ id: String, _ line: String) -> Music {
        Music(id: "ytm:playlist:\(id)", title: id, subtitle: line, kind: .album)
    }

    func testPlaysWeighMoreThanSongsKeptAndTheLeadArtistCounts() {
        let plays = (0..<3).map { Play(track: song("p\($0)", by: "Justice, Tame Impala"), playedAt: Date()) }
        let library = (0..<5).map { song("k\($0)", by: "Altare feat. LIANN") } + [song("k0", by: "Altare feat. LIANN")]
            + [song("x", by: "Corbin")]
        let taste = NewMusicPicks.taste(plays: plays, library: library)
        XCTAssertEqual(taste.map(\.name), ["Justice", "Altare", "Corbin"])
        XCTAssertEqual(taste.map(\.weight), [9, 5, 1], "three plays weigh 3 each; a song kept twice counts once")
    }

    func testReleaseYearsAndCreditsAreReadFromTheirLines() {
        XCTAssertEqual(YouTubeParsing.releaseYear("Altare • Single • 2026"), 2026)
        XCTAssertEqual(YouTubeParsing.releaseYear("Album • 2019"), 2019)
        XCTAssertNil(YouTubeParsing.releaseYear("Single • Altare"))
        XCTAssertEqual(NewMusicPicks.credits("Single • Justice, Tame Impala & SZA • 2026"), ["justice", "tame impala", "sza"])
    }

    func testOnlyRecentReleasesOfTheListenersArtistsComeFirstAndNoArtistCrowdsTheShelf() {
        let own = [
            ArtistReleases(artist: "Justice", weight: 9, releases: [
                release("j-old", "Justice • Album • 2016"),
                release("j-last", "Justice • Single • 2025"),
                release("j-new", "Justice • Album • 2026"),
            ]),
            ArtistReleases(artist: "Altare", weight: 5, releases: (1...5).map { release("a\($0)", "Altare • Single • 2026") }),
        ]
        let shelves = NewMusicPicks.shelves(own: own, related: [], everyone: [], year: 2026)
        XCTAssertEqual(shelves.map(\.title), ["New from Your Artists"])
        let picked = shelves[0].items.map(\.title)
        XCTAssertEqual(picked.first, "j-new", "this year's first, the more liked artist first")
        XCTAssertFalse(picked.contains("j-old"), "only this year's and last year's")
        XCTAssertEqual(picked.last, "j-last", "last year's after this year's")
        XCTAssertEqual(picked.filter { $0.hasPrefix("a") }.count, NewMusicPicks.perArtist)
    }

    func testRelatedArtistsAndMatchingReleasesFillTheTasteShelf() {
        let own = [ArtistReleases(artist: "Justice", weight: 9, releases: [release("j", "Justice • Single • 2026")])]
        let related = [ArtistReleases(artist: "Daft Punk", weight: 3, releases: [release("d", "Daft Punk • Album • 2026")])]
        let everyone = [
            release("other", "Single • Someone Else"),
            release("with-justice", "Single • Kavinsky & Justice"),
            release("j", "Single • Justice"),
            Music(id: "ytm:artist:x", title: "Justice", subtitle: "Artist", kind: .artist),
        ]
        let shelves = NewMusicPicks.shelves(own: own, related: related, everyone: everyone, year: 2026)
        XCTAssertEqual(shelves.map(\.title), ["New from Your Artists", "New for Your Taste"])
        XCTAssertEqual(shelves[1].items.map(\.title), ["d", "with-justice"],
                       "related artists, then releases everyone sees that credit a liked artist, nothing twice")
    }

    func testNothingNewFromLikedArtistsLeavesTheShelvesEmpty() {
        let own = [ArtistReleases(artist: "Justice", weight: 9, releases: [release("old", "Justice • Album • 2007")])]
        XCTAssertTrue(NewMusicPicks.shelves(own: own, related: [], everyone: [release("x", "Single • Someone")], year: 2026).isEmpty)
    }

    func testArtistLinksAndPagesAreRead() {
        let artistRun: JSONObject = ["text": "Justice", "navigationEndpoint": ["browseEndpoint": [
            "browseId": "UCjustice",
            "browseEndpointContextSupportedConfigs": ["browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ARTIST"]],
        ]]]
        let albumRun: JSONObject = ["text": "Hyperdrama", "navigationEndpoint": ["browseEndpoint": [
            "browseId": "MPREb_x",
            "browseEndpointContextSupportedConfigs": ["browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ALBUM"]],
        ]]]
        let search: JSONObject = ["contents": [["runs": [artistRun, ["text": " • "], albumRun]], ["runs": [artistRun]]]]
        XCTAssertEqual(YouTubeParsing.artistLinks(search), [.init(name: "Justice", browseID: "UCjustice")])

        func card(_ title: String, _ subtitle: String, page: String, browseID: String, playlist: String? = nil) -> JSONObject {
            var renderer: JSONObject = [
                "title": ["runs": [["text": title]]],
                "subtitle": ["runs": [["text": subtitle]]],
                "navigationEndpoint": ["browseEndpoint": [
                    "browseId": browseID,
                    "browseEndpointContextSupportedConfigs": ["browseEndpointContextMusicConfig": ["pageType": page]],
                ]],
            ]
            if let playlist {
                renderer["thumbnailOverlay"] = ["musicItemThumbnailOverlayRenderer": ["content": ["musicPlayButtonRenderer": [
                    "playNavigationEndpoint": ["watchPlaylistEndpoint": ["playlistId": playlist]],
                ]]]]
            }
            return ["musicTwoRowItemRenderer": renderer]
        }
        func shelf(_ title: String, _ cards: [JSONObject]) -> JSONObject {
            ["musicCarouselShelfRenderer": [
                "header": ["musicCarouselShelfBasicHeaderRenderer": ["title": ["runs": [["text": title]]]]],
                "contents": cards,
            ]]
        }
        let page: JSONObject = ["contents": ["sectionListRenderer": ["contents": [
            shelf("Albums", [card("Hyperdrama", "Album • 2024", page: "MUSIC_PAGE_TYPE_ALBUM", browseID: "MPREb_1", playlist: "OLAK1")]),
            shelf("Singles & EPs", [card("Generator", "2026", page: "MUSIC_PAGE_TYPE_ALBUM", browseID: "MPREb_2", playlist: "OLAK2")]),
            shelf("Featured on", [card("Other", "Album • 2026", page: "MUSIC_PAGE_TYPE_ALBUM", browseID: "MPREb_3", playlist: "OLAK3")]),
            shelf("Fans might also like", [card("Daft Punk", "1M subscribers", page: "MUSIC_PAGE_TYPE_ARTIST", browseID: "UCdaft")]),
        ]]]]
        let parsed = YouTubeParsing.artistPage(page, artist: "Justice")
        XCTAssertEqual(parsed.releases.map(\.title), ["Hyperdrama", "Generator"], "not what the artist only appears on")
        XCTAssertEqual(parsed.releases.map(\.subtitle), ["Justice • Album • 2024", "Justice • 2026"], "named after the artist")
        XCTAssertEqual(parsed.releases.map(\.id), ["ytm:playlist:OLAK1", "ytm:playlist:OLAK2"])
        XCTAssertEqual(parsed.related.map(\.id), ["ytm:artist:UCdaft"])
    }
}
