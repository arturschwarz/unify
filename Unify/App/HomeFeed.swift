import Foundation
import Observation

/// What the Home page gets from YouTube Music: its suggestions (personal when signed in to Google)
/// and the new releases. Read once an hour at most, or when asked.
@MainActor
@Observable
final class HomeFeed {
    private(set) var suggestions: [HomeShelf] = []
    private(set) var releases: [HomeShelf] = []
    /// Whether the new music is picked for the listener, rather than what everyone sees.
    private(set) var releasesArePersonal = false
    /// The listener's artists, asked for at each refresh.
    @ObservationIgnored var taste: @MainActor () -> [TasteArtist] = { [] }
    private(set) var loading = false
    private(set) var error: String?

    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var generation = 0

    func refresh(force: Bool = false) async {
        if !force {
            if loading { return }
            if let loadedAt, Date().timeIntervalSince(loadedAt) < 3600 { return }
        }
        generation += 1
        let attempt = generation
        loading = true
        let taste = taste()
        async let suggested = Self.capture { try await Self.suggestedShelves() }
        async let released = Self.capture { try await YouTubeMusic.shared.newReleaseShelves() }
        async let personal = NewMusicFeed.shared.releases(for: taste)
        let (home, new, mine) = await (suggested, released, personal)
        // A later refresh (an account signed in or out meanwhile) has the say.
        guard attempt == generation else { return }
        loading = false
        // A page that fails keeps what it showed before.
        if case .success(let shelves) = home { suggestions = shelves }
        let everyone = (try? new.get())?.flatMap(\.items) ?? []
        let year = Calendar.current.component(.year, from: Date())
        let picked = NewMusicPicks.shelves(own: mine.own, related: mine.related, everyone: everyone, year: year)
        if !picked.isEmpty {
            releases = picked
            releasesArePersonal = true
        } else if case .success(let shelves) = new {
            // Nothing new from anyone the listener likes (or nothing known of them yet).
            releases = shelves
            releasesArePersonal = false
        }
        switch (home, new) {
        case (.failure(let failure), _), (_, .failure(let failure)):
            error = failure.localizedDescription
            loadedAt = nil
        default:
            error = nil
            loadedAt = Date()
        }
    }

    /// The signed-in listener's own Home; the anonymous one without an account, or when theirs fails.
    private static func suggestedShelves() async throws -> [HomeShelf] {
        if await YouTubeAccount.shared.signedIn, let own = try? await YouTubeAccount.shared.homeShelves(), !own.isEmpty {
            return own
        }
        return try await YouTubeMusic.shared.homeShelves()
    }

    private static func capture(_ body: () async throws -> [HomeShelf]) async -> Result<[HomeShelf], Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }
}
