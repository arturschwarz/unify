import XCTest

/// The search page's state: when it asks the services, and when it shows what it has. The services are doubles.
@MainActor
final class MusicSearchTests: XCTestCase {
    private var asked = [String]()
    private var answer = SearchResults()

    override func setUp() {
        asked = []
        answer = SearchResults(playlists: [Music(id: "spotify:playlist:90s", title: "90s", subtitle: "Spotify", kind: .playlist)])
    }

    private func run(_ search: MusicSearch, _ text: String, _ scope: SearchScope = .all, submissions: Int = 0, spotify: Bool = true) async {
        await search.run(.init(text: text, scope: scope, submissions: submissions, spotify: spotify), pause: .milliseconds(1)) { text, _ in
            self.asked.append(text)
            return self.answer
        }
    }

    func testComingBackToTheResultsDoesNotSearchAgain() async {
        let search = MusicSearch()
        await run(search, "90s")
        XCTAssertEqual(search.outcome?.results.playlists.map(\.title), ["90s"])
        await run(search, "90s")
        XCTAssertEqual(asked, ["90s"], "the page shown again has its results")
        XCTAssertNotNil(search.outcome)
        await run(search, "90s", submissions: 1)
        await run(search, "90s", .youtube, submissions: 1)
        await run(search, "80s", .youtube, submissions: 1)
        XCTAssertEqual(asked, ["90s", "90s", "90s", "80s"], "Return, another source and other words search")
        await run(search, "80s", .youtube, submissions: 1, spotify: false)
        XCTAssertEqual(asked.count, 5, "so does signing in or out of Spotify")
    }

    func testAnEmptyFieldForgetsTheResultsAndAFailedSearchIsTriedAgain() async {
        let search = MusicSearch()
        await run(search, "90s")
        await run(search, "")
        XCTAssertNil(search.outcome)
        answer = SearchResults(errors: ["Spotify: offline"])
        await run(search, "90s")
        await run(search, "90s")
        XCTAssertEqual(asked, ["90s", "90s", "90s"])
        await run(search, "90s", .spotify, spotify: false)
        XCTAssertEqual(asked.count, 3, "Spotify alone is not searched without an account")
        XCTAssertNil(search.outcome)
    }

    func testASearchCutShortIsDoneWhenThePageIsShownAgain() async {
        let search = MusicSearch()
        let leaving = Task { await search.run(.init(text: "90s", scope: .all, submissions: 1, spotify: true)) { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return SearchResults()
        } }
        try? await Task.sleep(for: .milliseconds(50))
        leaving.cancel()
        await leaving.value
        XCTAssertNil(search.outcome)
        await run(search, "90s", submissions: 1)
        XCTAssertEqual(asked, ["90s"])
        XCTAssertFalse(search.searching)
    }

    func testResultsOfTheServicesAlternate() {
        let ids = ["spotify:playlist:a", "spotify:playlist:b", "ytm:playlist:c"]
        let mixed = SearchResults.interleave(ids.map { Music(id: $0, title: $0, subtitle: "", kind: .playlist) })
        XCTAssertEqual(mixed.map(\.id), ["ytm:playlist:c", "spotify:playlist:a", "spotify:playlist:b"])
    }
}
